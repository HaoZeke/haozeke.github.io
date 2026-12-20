;;; oc-ookcite.el --- OokCite org-cite export processor -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Rohit Goswami

;; Author: Rohit Goswami <rgoswami@ieee.org>
;; Maintainer: Rohit Goswami <rgoswami@ieee.org>
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (org "9.5") (citeproc "0.9"))
;; Keywords: bib, hypermedia, wp
;; URL: https://github.com/HaoZeke/ookcite.el

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; An org-cite export processor named `ookcite'.  Select it with

;;   #+bibliography: refs.bib
;;   #+cite_export: ookcite [CSL-STYLE-FILE]
;;   ...
;;   #+print_bibliography:

;; Org finds it by name, so `oc-ookcite' only has to be on the `load-path'.
;;
;; Formatting is left to the `csl' processor (oc-csl.el and citeproc-el).
;; This processor then rewrites the HTML so that it has the same markup as
;; Pandoc's citeproc with link-citations:
;;
;;   inline   <span class="citation" data-cites="KEY"><a href="#ref-KEY">...
;;   list     <div id="refs" class="references csl-bib-body hanging-indent">
;;   entry    <div id="ref-KEY" class="csl-entry">... a doi.org link ...</div>
;;
;; A page template that reads Pandoc's output, such as the OokCite bar on
;; rgoswami.me, therefore reads this one too.  Back-ends that are not
;; derived from HTML get the `csl' output unchanged.
;;
;; `oc-ookcite-setup-ox-hugo-pandoc' adds the Pandoc Lua filter ookcite.lua
;; after "--citeproc" in ox-hugo's Pandoc call, so that posts that cite with
;; [@key] and EXPORT_HUGO_PANDOC_CITATIONS get the same markup.
;;
;; The two routes also work in one post.  ox-hugo's Pandoc step does not look
;; at #+cite_export: with EXPORT_HUGO_PANDOC_CITATIONS it runs Pandoc over the
;; Markdown whenever a [@key] is left in it.  If the processor formatted its
;; own citations and list, the two lists would be numbered, sorted and
;; disambiguated apart.  So in an ox-hugo post that has Pandoc citations while
;; that step is on, the processor formats nothing: it writes each [cite:...] as
;; the Pandoc citation with the same meaning and prints no bibliography.
;; Pandoc's citeproc then formats everything once, and ookcite.lua links it as
;; it does for any [@key] post.  A post with only [cite:...] keeps the output
;; above, and a post with only [@key] is not touched.

;;; Code:

(require 'subr-x)
(require 'seq)
(require 'org-element)
(require 'ox)
(require 'oc)
(require 'oc-csl)

(defgroup oc-ookcite nil
  "OokCite org-cite export processor."
  :group 'org-cite
  :prefix "oc-ookcite-")

(defcustom oc-ookcite-link-doi t
  "Non-nil means add a doi.org link to a reference entry that has none."
  :type 'boolean
  :group 'oc-ookcite)

(defcustom oc-ookcite-pandoc-filter nil
  "File name of the Pandoc Lua filter ookcite.lua, or nil to look for it.
When nil the filter is searched for next to oc-ookcite.el and in its
pandoc subdirectory."
  :type '(choice (const :tag "Look next to the library" nil) file)
  :group 'oc-ookcite)

(defconst oc-ookcite--directory
  (file-name-directory (or load-file-name buffer-file-name default-directory))
  "Directory that oc-ookcite.el was loaded from.")

(declare-function org-cite-csl--processor "oc-csl" (info))
(declare-function org-cite-csl--output-format "oc-csl" (info))
(declare-function citeproc-proc-itemdata "citeproc-proc" (proc))
(declare-function citeproc-itd-getvar "citeproc-itemdata" (itd var))
(defvar org-hugo-pandoc-cite-pandoc-args-list)

(defun oc-ookcite--escape (string)
  "Return STRING escaped for an HTML attribute or text."
  (replace-regexp-in-string
   "[&<>\"]"
   (lambda (c)
     (pcase c ("&" "&amp;") ("<" "&lt;") (">" "&gt;") (_ "&quot;")))
   string t t))

(defun oc-ookcite--item-alists (info)
  "Return (NUMBERS . DOIS) for the Citeproc items in INFO.
NUMBERS is an alist (CITATION-NUMBER . KEY) and DOIS an alist (KEY . DOI).
Call this after rendering, when Citeproc has numbered the items."
  (let ((proc (org-cite-csl--processor info))
        numbers dois)
    (maphash
     (lambda (key itd)
       (when-let* ((number (citeproc-itd-getvar itd 'citation-number)))
         (push (cons (format "%s" number) key) numbers))
       (let ((doi (citeproc-itd-getvar itd 'DOI)))
         (when (and (stringp doi) (not (string-empty-p doi)))
           (push (cons key doi) dois))))
     (citeproc-proc-itemdata proc))
    (cons numbers dois)))

(defun oc-ookcite--link-cites (html numbers)
  "Point the bibliography links in the citation HTML at the Pandoc ids.
NUMBERS is an alist (CITATION-NUMBER . KEY).  A link to an unknown number is
left as it is."
  (replace-regexp-in-string
   "href=\"#citeproc_bib_item_\\([0-9]+\\)\""
   (lambda (match)
     (let ((key (cdr (assoc (save-match-data
                              (string-match "\\([0-9]+\\)\"\\'" match)
                              (match-string 1 match))
                            numbers))))
       (if key
           (format "href=\"#ref-%s\"" (oc-ookcite--escape key))
         match)))
   html t t))

(defun oc-ookcite--last-div-start (limit)
  "Return the start of the last closing div tag after LIMIT, or nil."
  (save-excursion
    (when (re-search-backward "</div>" limit t)
      (match-beginning 0))))

(defun oc-ookcite--rewrite-bibliography (html numbers dois)
  "Return the bibliography HTML with Pandoc's ids and a DOI link per entry.
NUMBERS is an alist (CITATION-NUMBER . KEY) and DOIS an alist (KEY . DOI)."
  (with-temp-buffer
    (insert html)
    (goto-char (point-min))
    (when (re-search-forward "<div class=\"csl-bib-body\">" nil t)
      (replace-match
       "<div id=\"refs\" class=\"references csl-bib-body hanging-indent\">"
       t t))
    (goto-char (point-min))
    (while (re-search-forward
            (concat "<div class=\"csl-entry\">"
                    "\\(?:<a id=\"citeproc_bib_item_\\([0-9]+\\)\"></a>\\)?")
            nil t)
      (let ((key (cdr (assoc (match-string 1) numbers))))
        (when key
          (replace-match
           (format "<div id=\"ref-%s\" class=\"csl-entry\">"
                   (oc-ookcite--escape key))
           t t)
          (let* ((start (point))
                 (next (save-excursion
                         (and (re-search-forward "<div class=\"csl-entry\">" nil t)
                              (match-beginning 0))))
                 (end (or next
                          (save-excursion
                            (goto-char (point-max))
                            (oc-ookcite--last-div-start start))
                          (point-max)))
                 (doi (cdr (assoc key dois))))
            (when (and oc-ookcite-link-doi doi
                       (not (save-excursion
                              (let ((case-fold-search t))
                                (goto-char start)
                                (re-search-forward "doi\\.org/" end t)))))
              (when-let* ((close (save-excursion
                                   (goto-char end)
                                   (oc-ookcite--last-div-start start))))
                (goto-char close)
                (insert (format " <a href=\"https://doi.org/%s\">doi:%s</a>"
                                (oc-ookcite--escape doi)
                                (oc-ookcite--escape doi)))))))))
    (buffer-string)))

(defun oc-ookcite--html-p (info)
  "Return non-nil when INFO is for a back-end that Citeproc renders as HTML."
  (eq (org-cite-csl--output-format info) 'html))

;;; Hand-over to Pandoc

(declare-function org-hugo--pandoc-citations-enabled-p "ox-hugo" (info))

(defconst oc-ookcite--pandoc-cite-regexp
  ;; Keep ':' away from '['.  Emacs treats `[:' as the start of a named
  ;; character class and signals `invalid-regexp' for `[^][:\n]'.
  "\\[\\(?:[^]:[\n]*[ \t]\\)?-?@[[:alnum:]_][^][]*\\]"
  "Match a Pandoc citation in text.")

(defun oc-ookcite--no-value-p (value)
  "Return non-nil when VALUE is empty or the word no."
  (or (null value)
      (and (stringp value)
           (member (downcase (string-trim value))
                   '("" "nil" "no" "false" "0")))))

(defun oc-ookcite--pandoc-enabled-p (info)
  "Return non-nil when ox-hugo will run Pandoc's citeproc for the post in INFO."
  (and (org-export-derived-backend-p (plist-get info :back-end) 'hugo)
       (or (not (oc-ookcite--no-value-p (plist-get info :hugo-pandoc-citations)))
           (and (fboundp 'org-hugo--pandoc-citations-enabled-p)
                (ignore-errors (org-hugo--pandoc-citations-enabled-p info))))))

(defun oc-ookcite--pandoc-content-p (info)
  "Return non-nil when the post in INFO has Pandoc citations or a nocite field."
  (or (let ((front-matter (plist-get info :hugo-custom-front-matter)))
        (and front-matter (string-match-p "nocite" (format "%s" front-matter))))
      (let ((tree (plist-get info :parse-tree)))
        (and tree
             (org-element-map tree '(plain-text export-snippet)
               (lambda (object)
                 (string-match-p oc-ookcite--pandoc-cite-regexp
                                 (if (stringp object)
                                     object
                                   (or (org-element-property :value object) ""))))
               info t)))))

(defun oc-ookcite--passthrough-p (info)
  "Return non-nil when INFO is a post whose citations Pandoc will format.
That is an ox-hugo post that has Pandoc citations while ox-hugo's Pandoc step
is on.  The answer is kept in INFO."
  (let ((answer (plist-get info :oc-ookcite-passthrough)))
    (if answer
        (eq answer 'yes)
      (let ((yes (and (oc-ookcite--pandoc-enabled-p info)
                      (oc-ookcite--pandoc-content-p info))))
        (plist-put info :oc-ookcite-passthrough (if yes 'yes 'no))
        yes))))

(defun oc-ookcite--plain (data)
  "Return the text of the secondary string DATA for a Pandoc citation, or nil.
Pandoc ends a citation at a bracket and splits it at a semicolon, so brackets
are removed and a semicolon becomes a comma."
  (when data
    (let ((text (org-trim (org-element-interpret-data data))))
      (setq text (replace-regexp-in-string "[][]" "" text))
      (setq text (replace-regexp-in-string ";" "," text))
      (setq text (replace-regexp-in-string "[ \t\n]+" " " text))
      (unless (string-empty-p text) text))))

(defun oc-ookcite--pandoc-style (citation)
  "Return the Pandoc form of the style of CITATION.
The value is `parenthetical', `text', `noauthor', or nil when
Pandoc has no form for the citation in the text (a nocite citation)."
  (let ((name (car (split-string (or (org-element-property :style citation) "")
                                 "/"))))
    (pcase name
      ((or "text" "t" "author" "a") 'text)
      ((or "noauthor" "na" "year" "y") 'noauthor)
      ((or "nocite" "n") nil)
      (_ 'parenthetical))))

(defun oc-ookcite--with-suffix (text suffix)
  "Return TEXT followed by SUFFIX, with the comma that Pandoc wants before it."
  (cond ((null suffix) text)
        ((string-match-p "\\`[,;.]" suffix) (concat text suffix))
        (t (concat text ", " suffix))))

(defun oc-ookcite--pandoc-markup (citation)
  "Return the Pandoc citation for the Org CITATION, or nil to print nothing.
The mapping is:

  [cite:@a]               [@a]
  [cite/t:@a]             @a
  [cite/na:@a]            [-@a]
  [cite:see @a p. 3; @b]  [see @a, p. 3; @b]

A global prefix goes in front of the first key and a global suffix after the
last.  A style with no Pandoc form is mapped to the nearest one: author is
text, year is noauthor, the variants bare, caps and full are dropped.  A nocite
style prints nothing.  In the text style a prefix is plain text before the key
and a suffix is put in brackets after it."
  (let ((style (oc-ookcite--pandoc-style citation))
        (references (seq-remove (lambda (reference)
                                  (equal (org-element-property :key reference) "*"))
                                (org-cite-get-references citation)))
        (global-prefix (oc-ookcite--plain (org-element-property :prefix citation)))
        (global-suffix (oc-ookcite--plain (org-element-property :suffix citation))))
    (when (and style references)
      (let* ((last (car (last references)))
             (parts
              (mapcar
               (lambda (reference)
                 (let* ((key (org-element-property :key reference))
                        (prefix (string-join
                                 (delq nil
                                       (list (and (eq reference (car references))
                                                  global-prefix)
                                             (oc-ookcite--plain
                                              (org-element-property :prefix reference))))
                                 " "))
                        (suffix (string-join
                                 (delq nil
                                       (list (oc-ookcite--plain
                                              (org-element-property :suffix reference))
                                             (and (eq reference last) global-suffix)))
                                 " "))
                        (prefix (unless (string-empty-p prefix) prefix))
                        (suffix (unless (string-empty-p suffix) suffix)))
                   (if (eq style 'text)
                       (concat (if prefix (concat prefix " ") "")
                               "@" key
                               (if suffix (format " [%s]" suffix) ""))
                     (concat (if prefix (concat prefix " ") "")
                             (if (eq style 'noauthor) "-@" "@")
                             (oc-ookcite--with-suffix key suffix)))))
               references)))
        (if (eq style 'text)
            (string-join parts "; ")
          (format "[%s]" (string-join parts "; ")))))))

;;; Export functions

(defun oc-ookcite-render-citation (citation style backend info)
  "Export CITATION, by Pandoc's markup or by the csl processor.
In an ox-hugo post that has Pandoc citations, CITATION becomes the Pandoc
citation with the same meaning and Pandoc's citeproc formats it.  Otherwise
the csl processor formats it, and the result is linked to its entries.
STYLE and BACKEND are those of the csl processor.  INFO is the export state."
  (if (oc-ookcite--passthrough-p info)
      (oc-ookcite--pandoc-markup citation)
    (let ((output (org-cite-csl-render-citation citation style backend info)))
      (if (not (and (stringp output)
                    (not (string-empty-p output))
                    (oc-ookcite--html-p info)))
          output
        (format "<span class=\"citation\" data-cites=\"%s\">%s</span>"
                (oc-ookcite--escape
                 (string-join (org-cite-get-references citation t) " "))
                (oc-ookcite--link-cites
                 output (car (oc-ookcite--item-alists info))))))))

(defun oc-ookcite-render-bibliography (keys files style props backend info)
  "Export the bibliography with the csl processor, then add ids and links.
KEYS, FILES, STYLE, PROPS and BACKEND are those of the csl processor.
INFO is the export state.  A post without [cite:...] has no KEYS and prints
nothing.  In a post whose citations go to Pandoc nothing is printed either:
Pandoc's citeproc prints the one list."
  (when (and keys (not (oc-ookcite--passthrough-p info)))
    (let ((output (org-cite-csl-render-bibliography
                   keys files style props backend info)))
      (if (not (and (stringp output) (oc-ookcite--html-p info)))
          output
        (let ((alists (oc-ookcite--item-alists info)))
          (oc-ookcite--rewrite-bibliography
           output (car alists) (cdr alists)))))))

(defun oc-ookcite--cite-styles ()
  "Return the cite styles of the csl processor."
  (let ((styles (org-cite-processor-cite-styles (org-cite-get-processor 'csl))))
    (if (functionp styles) (funcall styles) styles)))

(org-cite-register-processor 'ookcite
  :export-citation #'oc-ookcite-render-citation
  :export-bibliography #'oc-ookcite-render-bibliography
  :export-finalizer #'org-cite-csl-finalizer
  :cite-styles #'oc-ookcite--cite-styles)

;;; Pandoc route

(defun oc-ookcite-pandoc-filter-file ()
  "Return the file name of ookcite.lua, or signal an error."
  (or (and oc-ookcite-pandoc-filter (expand-file-name oc-ookcite-pandoc-filter))
      (locate-file "ookcite.lua"
                   (list oc-ookcite--directory
                         (expand-file-name "pandoc" oc-ookcite--directory)))
      (user-error "Cannot find ookcite.lua next to oc-ookcite.el")))

(defun oc-ookcite--add-pandoc-filter ()
  "Append the ookcite.lua filter to ox-hugo's Pandoc arguments, once."
  (let ((arg (concat "--lua-filter=" (oc-ookcite-pandoc-filter-file))))
    (unless (member arg org-hugo-pandoc-cite-pandoc-args-list)
      (setq org-hugo-pandoc-cite-pandoc-args-list
            (append org-hugo-pandoc-cite-pandoc-args-list (list arg))))))

(defun oc-ookcite--after-pandoc-cite-load (file)
  "Add the Pandoc filter when FILE is ox-hugo-pandoc-cite.
`after-load-functions' passes the absolute name of the file just loaded.
ox-hugo requires that library during export, after this package is loaded,
and that library sets the Pandoc argument list as it loads."
  (when (and (stringp file)
             (string-match-p "\\`\\(?:.*/\\)?ox-hugo-pandoc-cite\\.elc?\\'" file))
    (oc-ookcite--add-pandoc-filter)))

;;;###autoload
(defun oc-ookcite-setup-ox-hugo-pandoc ()
  "Run the ookcite.lua filter after citeproc in ox-hugo's Pandoc call.
The filter gives posts that cite with [@key] the same links as the
`ookcite' processor, including a post that cites with [cite:@key] as well,
because the processor hands those citations to Pandoc.  Calling this again
changes nothing.  The arguments are appended once ox-hugo-pandoc-cite is
loaded, because that library sets them when it loads."
  (if (featurep 'ox-hugo-pandoc-cite)
      (oc-ookcite--add-pandoc-filter)
    (add-hook 'after-load-functions #'oc-ookcite--after-pandoc-cite-load)))

(provide 'oc-ookcite)
;;; oc-ookcite.el ends here

