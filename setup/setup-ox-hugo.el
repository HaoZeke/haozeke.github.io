;;; package --- Setup ox-hugo preliminaries

;; Copyright (C) 2021 Rohit Goswami

;; Author: Rohit Goswami <rohit[dot]goswami[at]aol[dot]com>
;; Keywords: use-package, ox-hugo, org-mode
;; License: MIT

;;; Commentary:

;; Setup to export Org files to Hugo-compatible Markdown using
;; `ox-hugo' in an "emacs -Q" environment.

;;; Code:
(require 'package)
(setq package-user-dir
      (expand-file-name ".emacs-packages" (file-name-directory load-file-name)))
(setq package-enable-at-startup nil)
(unless package-archive-contents
  (setq package-archives
        '(("melpa" . "https://melpa.org/packages/")
          ("gnu" . "https://elpa.gnu.org/packages/")
          ("nongnu" . "https://elpa.nongnu.org/nongnu/")
          ))
  )
(package-initialize)

;; Function to check if any required package is missing
(defun required-packages-missing-p (packages)
  (let ((missing-packages (seq-filter
                           (lambda (package)
                             (not (package-installed-p package)))
                           packages)))
    (if missing-packages t nil)))

;; List of required packages
(defvar required-packages '(use-package org org-contrib htmlize lua-mode ox-hugo citeproc))

;; Refresh package contents only if any required package is missing
(when (required-packages-missing-p required-packages)
  (package-refresh-contents))

;; Install and setup use-package
(unless (package-installed-p 'use-package)
  (package-refresh-contents)
  (package-install 'use-package)
  )

(eval-when-compile
  (require 'use-package))
;; Always install things here
(require 'use-package-ensure)
(setq use-package-always-ensure t)

;; Get more dependencies
;; xref versions here:
;; https://elpa.gnu.org/packages/org.html
(use-package org)
(use-package org-contrib)
(use-package htmlize)
(use-package tomelr)
(use-package lua-mode)
(org-reload) ;; Fixes the issue with collect-keywords
(use-package ox-hugo)

;; Each batch export scans the sibling Org files. Two exports can run at
;; once without locking the same index or writing the editor's list of IDs.
(defvar rg-export--id-file nil)
(when (and noninteractive (not rg-export--id-file))
  (setq rg-export--id-file (make-temp-file "org-export-ids-" nil nil "nil\n")
        org-id-locations-file rg-export--id-file
        org-id-locations nil
        org-id-files nil)
  (add-hook 'kill-emacs-hook
            (lambda ()
              (when (file-exists-p rg-export--id-file)
                (delete-file rg-export--id-file)))
            100))

;; Prefer the in-tree exporter (Org 9.7+ same-file cross-post link fix) over the
;; MELPA copy until upstream merges. MELPA still supplies ox-blackfriday and
;; companions; this reloads only ox-hugo.el.
(let ((vendor-ox-hugo (expand-file-name "vendor/ox-hugo.el"
                                        (file-name-directory load-file-name))))
  (when (file-exists-p vendor-ox-hugo)
    (load vendor-ox-hugo nil 'nomessage)))

;; Copy plot originals before preparing the light and dark Hugo sources.
(add-to-list 'org-hugo-external-file-extensions-allowed-for-copying "webp")

(defun rg-csl--hugo-lang-before (info)
  "Use the document language of INFO as the language ox-hugo records.
HUGO_LOCALE still wins when the post names one.
The default language stays out of this choice so CJK detection can still
read the environment."
  (let ((doc (and (consp info) (org-string-nw-p (plist-get info :language)))))
    (when (and doc
               (null (plist-get info :lang-iso-code))
               (null (plist-get info :hugo-locale))
               (not (equal doc org-export-default-language)))
      (let ((lang (replace-regexp-in-string "\\`\\([a-z]+_[A-Z]+\\).*\\'" "\\1" doc))
            (tail info))
        (while (cddr tail)
          (setq tail (cddr tail)))
        (setcdr (cdr tail) (list :lang-iso-code lang))))))
(with-eval-after-load 'ox-hugo
  (advice-add 'org-hugo--get-lang :before #'rg-csl--hugo-lang-before))
(defun rg-csl--long-term-text (orig term terms)
  "Return the long form of \"and\" in TERMS, or what ORIG returns.
ORIG is `citeproc-term-text-from-terms'. It returns the first entry
named TERM, whatever its form. The locale files list the long form
of \"and\" ahead of its symbol. A style can also carry terms of its
own for the document language, as ieee-full-names.csl does for
English and apa.csl for French. `citeproc-term-list-update' then
merges the two lists and puts the symbol first, so and=\"text\"
would print an ampersand. Every other term keeps the first entry.
Month text uses `citeproc-term-inflected-text'."
  (if (not (equal term "and"))
      (funcall orig term terms)
    (let ((long (seq-find
                 (lambda (entry)
                   (and (equal "and" (citeproc-term-name entry))
                        (eq (citeproc-term-form entry) 'long)))
                 terms)))
      (if long
          (citeproc-term-text long)
        (funcall orig term terms)))))
(with-eval-after-load 'citeproc-term
  (advice-add 'citeproc-term-text-from-terms :around #'rg-csl--long-term-text))
;; Citations. Org citations ([cite:@key] with #+print_bibliography:) are
;; formatted by citeproc and printed by the ookcite processor, which writes the
;; ids and links that Pandoc's citeproc writes. Posts that cite with [@key]
;; keep ox-hugo's Pandoc route; ookcite.lua runs after its --citeproc step.
;; A post that uses both forms hands each [cite:@key] to Pandoc as [@key], so
;; one citeproc pass numbers, sorts and disambiguates every citation.
;; ox-hugo adds the one References heading. The processor prints no
;; bibliography in that case.
;; The two files and the Lua filter are copies of ookcite.el at the commit
;; named in setup/vendor/ookcite/README.org; drop them once ookcite.el is on
;; MELPA.
(use-package citeproc)
;; Site default: change this variable. It names ieee-full-names.csl
;; (numeric, full given names) in content-org/biblio/csl/.
;; A post on either route may name a style id. Org uses
;; #+cite_export: ookcite apa. Pandoc uses csl: apa in front matter.
;; A vendored file with that id wins. Otherwise the id is read from the
;; pinned styles checkout (setup/csl-styles.pin). A missing id stops
;; the export. chicago-author-date-full-names.csl and ieee.csl stay
;; vendored for a per-post override.
(defvar rg-default-csl-style "ieee-full-names.csl"
  "File name, in content-org/biblio/csl/, of the default CSL style.")
(defvar rg-csl-resolve-script nil
  "Absolute path of setup/resolve-csl.py. The setup below sets it.")

(defvar haozeke-site-root nil
  "Hugo project directory. The setup below sets it when Emacs loads.")

(defvar haozeke-default-csl-file nil
  "Absolute path of the default CSL style. The setup below sets it.")

(defvar haozeke-default-csl-pandoc-args nil
  "Pandoc arguments that install the default CSL style before citeproc.")

(defun haozeke--bibliography-names (value)
  "Return bibliography file names from VALUE.
VALUE is a string, a list of strings, or nil. During export,
org-cite replaces the bibliography keyword with that list. A
string may name several files separated by commas or newlines."
  (cond
   ((stringp value)
    (delq nil
          (mapcar (lambda (item)
                    (org-string-nw-p (org-trim item)))
                  (split-string value "[,\n]+" t))))
   ((listp value)
    (delq nil
          (mapcar (lambda (item)
                    (and (stringp item) (org-string-nw-p (org-trim item))))
                  value)))
   (t nil)))

(defun haozeke-cite-bibliography-files (info)
  "Return site-root relative bibliography files this post's export reads.
INFO is the ox-hugo export state. A post property wins, which is
how the Pandoc route chooses its files. Otherwise INFO's
bibliography value is used, and a Pandoc post drops the global
bibliography that org-cite appended. Org-cite posts keep that
global file after the post's own list."
  (let* ((prop (ignore-errors
                 (org-string-nw-p
                  (org-entry-get nil "EXPORT_BIBLIOGRAPHY" :inherit))))
         (named (haozeke--bibliography-names
                 (or prop (plist-get info :bibliography))))
         (org-dir (expand-file-name "content-org" haozeke-site-root))
         (normalize
          (lambda (file)
            (let* ((abs (if (file-name-absolute-p file)
                            (expand-file-name file)
                          (expand-file-name file org-dir)))
                   (rel (file-relative-name abs haozeke-site-root)))
              (and (file-exists-p abs)
                   (not (string-prefix-p ".." rel))
                   (string-prefix-p "content-org/biblio/" rel)
                   (string-suffix-p ".bib" rel)
                   rel))))
         (pandoc (and (fboundp 'org-hugo--pandoc-citations-enabled-p)
                      (org-hugo--pandoc-citations-enabled-p info)))
         (global-abs (mapcar #'expand-file-name
                             (or org-cite-global-bibliography '())))
         (local (if (and pandoc (not prop))
                    (delq nil
                          (mapcar (lambda (file)
                                    (unless (and (file-name-absolute-p file)
                                                 (member (expand-file-name file)
                                                         global-abs))
                                      file))
                                  named))
                  named))
         (files (mapcar normalize local)))
    (unless pandoc
      (setq files (append files
                          (mapcar normalize org-cite-global-bibliography))))
    (delq nil (delete-dups files))))

(defun haozeke-insert-cite-bib (text files)
  "Return TEXT with cite_bib set to FILES when the front matter lacks it.
The Hugo bibliography partial reads that list and does not print it.
The caller's match data is kept."
  (save-match-data
    (cond
     ((or (null text) (null files)) text)
     ((string-match "\\`---\n\\(?:.*\n\\)*?cite_bib:" text) text)
     ((string-match "\\`---\n\\(\\(?:.*\n\\)*?\\)\\(---\n\\)" text)
      ;; Read both positions now. A regexp that ran before the last use
      ;; would replace the match data.
      (let* ((fm-end (match-end 1))
             (close-start (match-beginning 2))
             (line (concat "cite_bib: ["
                           (mapconcat (lambda (file) (format "%S" file))
                                      files ", ")
                           "]\n")))
        (concat (substring text 0 fm-end)
                line
                (substring text close-start))))
     (t text))))

(defun rg-csl--yaml-scalar (raw)
  "Return the YAML scalar in RAW, without one pair of matching quotes."
  (setq raw (save-match-data (string-trim raw)))
  (when (and (>= (length raw) 2)
             (or (and (eq (aref raw 0) ?\")
                      (eq (aref raw (1- (length raw))) ?\"))
                 (and (eq (aref raw 0) ?')
                      (eq (aref raw (1- (length raw))) ?'))))
    (setq raw (substring raw 1 -1)))
  raw)

(defun rg-csl-resolve (spec)
  "Return the absolute CSL file for SPEC.
SPEC is a style id such as \"apa\", a file name, or a path.
Vendored styles win over the pinned checkout. A dependent style
is followed to its parent and keeps the dependent style's locale.
A missing id is an error.
The caller's match data is kept, because advice calls this."
  (save-match-data (rg-csl--resolve spec)))

(defun rg-csl--resolve (spec)
  "Return the absolute CSL file for SPEC. See `rg-csl-resolve'."
  (unless (and (stringp spec) (org-string-nw-p spec))
    (error "rg-csl: no style was named and the site default is unset"))
  (unless (and rg-csl-resolve-script (file-exists-p rg-csl-resolve-script))
    (error "rg-csl: resolver is missing: %s" rg-csl-resolve-script))
  (let ((python (or (executable-find "python3")
                    (error "rg-csl: python3 is not on PATH")))
        (out (generate-new-buffer " *rg-csl-out*")))
    (unwind-protect
        (let ((code (call-process python nil (list out t) nil
                                  rg-csl-resolve-script spec)))
          (with-current-buffer out
            (unless (eq code 0)
              (error "%s" (string-trim (buffer-string))))
            (let ((path (string-trim (buffer-string))))
              (unless (file-exists-p path)
                (error "rg-csl: resolved style is not a file: %s" path))
              (message "rg-csl: %s -> %s" spec path)
              path)))
      (kill-buffer out))))

(defun rg-csl--style-locale-attribute (path)
  "Return the default-locale attribute of the CSL file PATH, or nil."
  (with-temp-buffer
    (insert-file-contents path)
    (goto-char (point-min))
    (save-match-data
      (let ((tag (and (re-search-forward "<style\\b[^>]*>" nil t)
                      (match-string 0))))
        (and tag
             (string-match "\\s-default-locale\\s-*=\\s-*[\"']\\([^\"']+\\)[\"']" tag)
             (match-string 1 tag))))))

(defun rg-csl--style-default-locale (path)
  "Return the default-locale of the CSL file PATH, or \"en-US\"."
  (or (rg-csl--style-locale-attribute path) "en-US"))

(defun rg-csl--citeproc-locale-tag (locale)
  "Return the locale tag whose file citeproc reads for LOCALE.
A tag that contains a hyphen is kept, as are la, eu and ar.
Any other bare language is extended by `citeproc-locale--extend',
so de is read as de-DE and en as en-US."
  (cond
   ((string-match-p "-" locale) locale)
   ((and (boundp 'citeproc-locale--simple-locales)
         (member locale citeproc-locale--simple-locales))
    locale)
   ((fboundp 'citeproc-locale--extend)
    (citeproc-locale--extend locale))
   (t (error "rg-csl: citeproc is not loaded, so locale %s cannot be checked"
             locale))))

(defun rg-csl--locale-file-tag (path &optional locale)
  "Return the locale tag whose file citeproc reads for the CSL file PATH.
LOCALE is the document language. The style's default-locale wins
when PATH names one. Otherwise LOCALE, or en. The tag is what
`rg-csl--citeproc-locale-tag' returns, so fr is fr-FR."
  (rg-csl--citeproc-locale-tag
   (or (rg-csl--style-locale-attribute path) locale "en")))

(defun rg-csl--require-org-locale (path locales &optional locale)
  "Return PATH when LOCALES has the locale file citeproc will read.
citeproc uses the style's default-locale when PATH has one.
Otherwise it uses LOCALE, the document language, or en.
citeproc-locale-getter-from-dir opens locales-TAG.xml and, when
that file is missing, renders en-US. TAG comes from
`rg-csl--locale-file-tag'. locales-de.xml does not satisfy a
de-DE style, and locales-fr.xml does not satisfy fr."
  (let* ((tag (rg-csl--locale-file-tag path locale))
         (file (expand-file-name (concat "locales-" tag ".xml") locales)))
    (unless (file-exists-p file)
      (error "rg-csl: CSL locale %s is missing in %s. Run scripts/fetch-csl-styles.sh"
             tag locales))
    path))

(defun rg-csl-oc-style-file (info)
  "Resolve the Org citation style for INFO, including a bare style id.
The site default is used when the post names no style. The locale
citeproc will read must be in the Org locales directory.
A style with no default-locale is read in the document language."
  (let ((path (rg-csl-resolve
               (or (org-cite-bibliography-style info) haozeke-default-csl-file)))
        (locales (or (and (boundp 'org-cite-csl-locales-dir)
                          org-cite-csl-locales-dir)
                     (expand-file-name "setup/.csl-locales" haozeke-site-root))))
    (rg-csl--require-org-locale path locales (plist-get info :language))))

(defun rg-csl--rewrite-front-matter (fm)
  "Resolve csl and citation-style values in front matter FM."
  (dolist (key '("csl" "citation-style"))
    (let ((re (format "^%s:[ \t]*\\(.*\\)\n" key))
          (start 0))
      (while (string-match re fm start)
        (let* ((beg (match-beginning 0))
               (end (match-end 0))
               (spec (rg-csl--yaml-scalar (match-string 1 fm)))
               (line (format "%s: %S\n" key (rg-csl-resolve spec))))
          (setq fm (concat (substring fm 0 beg) line (substring fm end)))
          (setq start (+ beg (length line)))))))
  fm)

(defvar rg-csl--pandoc-original-fm nil
  "Front matter of the file Pandoc is about to read, before the style rewrite.
Nil when that file had no front matter.")

(defvar rg-csl--pandoc-fm-fence "---"
  "Fence of the front matter saved in `rg-csl--pandoc-original-fm'.")

(defvar rg-csl--pandoc-note-style nil
  "Non-nil when the CSL style Pandoc is about to read is a note style.")

(defconst rg-csl--note-marker
  "<div id=\"refs\" class=\"references\" data-rg-note-style=\"1\"></div>"
  "Marker that makes ox-hugo keep Pandoc output from a note style.
It is removed again before the page is written.")

(defun rg-csl--note-style-p (path)
  "Non-nil when the CSL file PATH is a note style."
  (with-temp-buffer
    (insert-file-contents path)
    (goto-char (point-min))
    (and (re-search-forward "<style\\b[^>]*>" nil t)
         (string-match-p "\\s-class\\s-*=\\s-*[\"']note[\"']"
                         (match-string 0)))))

(defvar rg-csl--pandoc-document-language nil
  "Language of the post whose Pandoc citations are being formatted.
Nil outside an export, such as a direct rewrite of a Markdown file.")

(defun rg-csl-with-document-language (orig info &rest args)
  "Call ORIG with INFO and ARGS while the language of INFO is recorded.
ORIG is `org-hugo-pandoc-cite--parse-citations'. The Pandoc route
reads that language when it rewrites the file Pandoc is about to see.
The binding ends with ORIG, so the next post keeps its own language."
  (let ((rg-csl--pandoc-document-language
         (org-string-nw-p (plist-get info :language))))
    (apply orig info args)))

(defun rg-csl--document-language ()
  "Return the language of the post being exported, or \"en\"."
  (or rg-csl--pandoc-document-language "en"))

(defun rg-csl--set-yaml-lang (fm tag)
  "Return FM with its lang line set to TAG.
Pandoc citeproc prefers lang to the style's default-locale, so
TAG is that attribute when the style names one."
  (let ((line (format "lang: %s\n" tag)))
    (if (string-match "^lang:[ \t]*.*\n" fm)
        (replace-match line t t fm)
      (concat line fm))))

(defun rg-csl-rewrite-pandoc-file (file &rest _ignore)
  "Rewrite style ids in the YAML front matter of FILE to local paths.
Extra arguments are ignored so this can run before Pandoc.
The original front matter is kept so it can be put back afterwards.
A YAML file also gains lang, and the export stops when the locale
file for that lang is missing. ox-hugo adds a locale field only
when HUGO_WITH_LOCALE is set. A YAML front matter keeps that field
in the file Pandoc reads. A TOML front matter makes ox-hugo build
a smaller YAML for Pandoc, and that YAML omits the field. Pandoc
citeproc uses lang when lang is present, and otherwise uses locale."
  (let ((text (with-temp-buffer
                (insert-file-contents file)
                (buffer-string))))
    (setq rg-csl--pandoc-original-fm nil
          rg-csl--pandoc-note-style nil)
    (save-match-data
      (when (string-match "\\`\\(---\\|\\+\\+\\+\\)\n\\(\\(?:.*\n\\)*?\\)\\1\n" text)
        ;; Read the fence, the front matter, and the body start before
        ;; the rewrite. It runs regexps of its own and so replaces the
        ;; match data.
        (let* ((fence (match-string 1 text))
               (fm (match-string 2 text))
               (body-start (match-end 0))
               (new (if (equal fence "---") (rg-csl--rewrite-front-matter fm) fm))
               (style (if (string-match "^\\(?:csl\\|citation-style\\)\\(?:[ \t]*:[ \t]*\\|[ \t]*=[ \t]*\\)\\(.*\\)\n" new)
                          (rg-csl--yaml-scalar (match-string 1 new))
                        haozeke-default-csl-file)))
          (when (and style (not (file-exists-p style)))
            (setq style (ignore-errors (rg-csl-resolve style))))
          (when (and style (file-exists-p style))
            (setq rg-csl--pandoc-note-style (rg-csl--note-style-p style))
            (when (equal fence "---")
              (let ((locales (or (and (boundp 'org-cite-csl-locales-dir)
                                      org-cite-csl-locales-dir)
                                 (expand-file-name "setup/.csl-locales"
                                                   haozeke-site-root)))
                    (doc (rg-csl--document-language)))
                ;; Stop before writing. A missing file must not reach
                ;; Pandoc, which would render its embedded English.
                (rg-csl--require-org-locale style locales doc)
                (setq new (rg-csl--set-yaml-lang
                           new (rg-csl--locale-file-tag style doc))))))
          (setq rg-csl--pandoc-original-fm fm
                rg-csl--pandoc-fm-fence fence)
          (let* ((body (substring text body-start))
                 (held (rg-hold-caption-notes body)))
            (unless (and (equal fm new) (equal body held))
              (write-region (concat fence "\n" new fence "\n" held)
                            nil file nil 'silent))))))
    nil))

(defun rg-csl-keep-note-pandoc-output (pandoc-outfile)
  "Keep Pandoc output from a note style by adding a references marker.
PANDOC-OUTFILE is the file `org-hugo-pandoc-cite--run-pandoc' wrote.
A note style writes footnotes and no references div, so ox-hugo would
otherwise discard that output. The marker is removed again by
`rg-fix-pandoc-output-around'."
  (save-match-data
    (when (and rg-csl--pandoc-note-style
               (stringp pandoc-outfile)
               (file-exists-p pandoc-outfile))
      (with-temp-buffer
        (insert-file-contents pandoc-outfile)
        (goto-char (point-min))
        (unless (re-search-forward org-hugo-pandoc-cite--references-header-regexp nil t)
          (goto-char (point-min))
          (when (re-search-forward "^\\[\\^fn:[^]\\n]+\\]:" nil t)
            (goto-char (point-max))
            (unless (bolp) (insert "\n"))
            (insert "\n" rg-csl--note-marker "\n")
            (write-region (point-min) (point-max) pandoc-outfile nil 'silent))))))
  pandoc-outfile)

(defun rg-csl--restore-original-fm (file)
  "Put the front matter saved before the style rewrite back into FILE.
The rewrite is only for Pandoc. The published page keeps the style id."
  (when (and rg-csl--pandoc-original-fm
             (stringp file)
             (file-exists-p file))
    (let ((text (with-temp-buffer
                  (insert-file-contents file)
                  (buffer-string))))
      (save-match-data
        (when (string-match (concat "\\`"
                                    (regexp-quote rg-csl--pandoc-fm-fence)
                                    "\n\\(?:.*\n\\)*?"
                                    (regexp-quote rg-csl--pandoc-fm-fence)
                                    "\n")
                            text)
          (let ((restored (concat rg-csl--pandoc-fm-fence "\n"
                                  rg-csl--pandoc-original-fm
                                  rg-csl--pandoc-fm-fence "\n"
                                  (rg-show-square-brackets (substring text (match-end 0))))))
            (unless (equal restored text)
              (write-region restored nil file nil 'silent))))))))


(defun rg-csl-restore-pandoc-file (orig file bib-list)
  "Run ORIG, then put the original front matter back in FILE.
ORIG is `org-hugo-pandoc-cite--run-pandoc'. The style rewrite is only
for Pandoc, so a discarded Pandoc result does not publish an absolute
style path. The front matter is restored even when Pandoc signals an error."
  (unwind-protect
      (rg-csl-keep-note-pandoc-output (funcall orig file bib-list))
    (rg-csl--restore-original-fm file)))

(defun rg-csl-drop-note-marker (content)
  "Return CONTENT without the note-style marker and its References heading.
ox-hugo inserts that heading in front of the marker. With Goldmark off
it also inserts an empty div between the marker's opening tag and its
close, because its regexp matches only the opening tag. Neither the
heading nor the marker is published."
  (save-match-data
    (replace-regexp-in-string
     (concat "\\(?:\\(\\`\\|\n\\)#+ [^\n]*{#references}\n+\\)?"
             (regexp-quote "<div id=\"refs\" class=\"references\" data-rg-note-style=\"1\">")
             "\\(?:\n  <div></div>\n\\)?"
             "</div>\n?")
     (lambda (found)
       (if (eq (aref found 0) ?\n) "\n" ""))
     content t t)))

(defconst rg-bracket-mark-open (string #xE000)
  "Stands for the opening bracket of an escaped pair while ox-hugo runs.
A private-use character that no post text holds.")

(defconst rg-bracket-mark-close (string #xE001)
  "Stands for the closing bracket of an escaped pair while ox-hugo runs.")

(defun rg-hold-caption-notes (body)
  "Keep a repeated note in a caption from becoming a new note in Pandoc.
Use the same brackets as for escaped text. Pandoc numbers footnotes
by occurrence, so refer to the number of the first occurrence."
  (if (not (string-match-p "^{{< figure .*\\[\\^fn:" body)) body
    (with-temp-buffer
      (insert body)
      (goto-char (point-min))
      (let ((n 0) seen)
        (while (re-search-forward "\\[\\^fn:\\([0-9]+\\)\\]" nil t)
          (let* ((label (match-string 1))
                 (first (cdr (assoc label seen))))
            (cond
             ((and (= (match-beginning 0) (line-beginning-position)) (looking-at-p ":")))
             ((and first (save-excursion
                           (beginning-of-line)
                           (looking-at-p "{{< figure ")))
              (replace-match (concat rg-bracket-mark-open "^fn:"
                                     (number-to-string first) rg-bracket-mark-close)
                             t t))
             (t
              (cl-incf n)
              (unless first (push (cons label n) seen)))))))
      (buffer-string))))

(defun rg-escaped-bracket-p (text index)
  "Non-nil when the bracket in TEXT at INDEX has a backslash before it."
  (and (> index 0)
       (let ((ch (aref text index)))
         (and (or (= ch ?\[) (= ch ?\]))
              (= (aref text (1- index)) ?\\)))))

(defun rg-escaped-bracket-pairs (text)
  "Return escaped square-bracket pairs in TEXT as (OPEN . CLOSE) indexes.
A bracket is escaped when the character before it is a backslash.
Pairs nest, so an inner escaped bracket closes the inner pair and not
the outer one. Two pairs on one line stay separate. A pair may wrap
across a line, as Pandoc does when it wraps a long org link. An escaped
bracket with no mate is not a pair."
  (let ((stack nil)
        (pairs nil)
        (i 0)
        (n (length text)))
    (while (< i n)
      (when (rg-escaped-bracket-p text i)
        (if (= (aref text i) ?\[)
            (push i stack)
          (when stack
            (push (cons (pop stack) i) pairs))))
      (setq i (1+ i)))
    (nreverse pairs)))

(defun rg-rewrite-escaped-brackets (text open-mark close-mark)
  "Return TEXT with each paired escaped bracket written as a mark.
One backslash before each paired bracket is dropped. OPEN-MARK replaces
the opening bracket and CLOSE-MARK the closing one. A backslash in the
body is kept. An escaped bracket with no mate is left as it is."
  (let ((drop (make-hash-table))
        (marks (make-hash-table))
        (out ""))
    (dolist (pair (rg-escaped-bracket-pairs text))
      (puthash (1- (car pair)) t drop)
      (puthash (1- (cdr pair)) t drop)
      (puthash (car pair) open-mark marks)
      (puthash (cdr pair) close-mark marks))
    (dotimes (i (length text))
      (unless (gethash i drop)
        (setq out (concat out (or (gethash i marks)
                                  (substring text i (1+ i)))))))
    out))

(defun rg-unescape-square-brackets (content)
  "Return CONTENT with each escaped square-bracket pair unescaped.
Pandoc writes a numeric citation as a link whose text is the number
between escaped brackets, and a display equation on one line the same
way. The pair body may hold backslashes, as in an equation, and may
hold another escaped pair. The brackets are replaced as text and not
as a template, so a backslash in the body is kept as it is."
  (rg-rewrite-escaped-brackets content "[" "]"))

(defun rg-hide-square-brackets (content)
  "Return CONTENT with each escaped pair written between marker characters.
No escaped pair is left, including a pair nested in another, so the
step in `org-hugo-pandoc-cite--fix-pandoc-output' that unescapes them
finds nothing. That step matches greedily and passes the match to
`replace-match' as a template, so a backslash in the body, or two
pairs on one line, ends the export with the error \"Invalid use of
backslash in replacement text\"."
  (rg-rewrite-escaped-brackets content rg-bracket-mark-open
                               rg-bracket-mark-close))

(defun rg-show-square-brackets (content)
  "Return CONTENT with each marker from `rg-hide-square-brackets' a bracket."
  (save-match-data
    (replace-regexp-in-string
     (concat rg-bracket-mark-open "\\|" rg-bracket-mark-close)
     (lambda (mark)
       (if (equal mark rg-bracket-mark-open) "[" "]"))
     content t t)))

(defun rg-fix-pandoc-output-around (orig content &rest args)
  "Run ORIG on CONTENT with its escaped bracket pairs held back.
ORIG is `org-hugo-pandoc-cite--fix-pandoc-output' and ARGS are its other
arguments. The pairs come back as plain brackets in the result."
  (let ((out (apply orig
                    (if (stringp content)
                        (rg-hide-square-brackets content)
                      content)
                    args)))
    (if (stringp out)
        (rg-csl-drop-note-marker (rg-show-square-brackets out))
      out)))

(defun haozeke-add-cite-bib-front-matter (orig-fun body backend info)
  "Record the bibliography files this post exported.
ORIG-FUN is `org-hugo-body-filter'. BODY, BACKEND and INFO are
its arguments. Pandoc posts are rewritten from `org-hugo--fm'
after this filter returns, so that copy is updated too."
  (let ((out (funcall orig-fun body backend info))
        (files (haozeke-cite-bibliography-files info)))
    (when files
      (save-match-data
        (setq org-hugo--fm (haozeke-insert-cite-bib org-hugo--fm files))
        (setq out (haozeke-insert-cite-bib out files))))
    out))

(let* ((setup-dir (file-name-directory load-file-name))
       (vendor-ookcite (expand-file-name "vendor/ookcite" setup-dir))
       (default-csl (expand-file-name
                     rg-default-csl-style
                     (expand-file-name "../content-org/biblio/csl/"
                                       setup-dir))))
  (setq haozeke-site-root (expand-file-name ".." setup-dir))
  (setq rg-csl-resolve-script
        (expand-file-name "resolve-csl.py" setup-dir))
  (setq haozeke-default-csl-file default-csl)
  (setq haozeke-default-csl-pandoc-args
        (list (concat "--lua-filter="
                      (expand-file-name "default-csl.lua" setup-dir))
              (concat "--metadata=default-csl:" default-csl)))
  (unless (file-exists-p default-csl)
    (error "Missing CSL style %s" default-csl))
  ;; Org posts cite from the author's own bibliography as well as the file
  ;; named by #+bibliography:, which the Pandoc route reads on its own.
  (setq org-cite-global-bibliography
        (list (expand-file-name "../content-org/biblio/myWork.bib" setup-dir)))
  (when (file-directory-p vendor-ookcite)
    (add-to-list 'load-path vendor-ookcite)
    (require 'oc-ookcite)
    (oc-ookcite-setup-ox-hugo-pandoc))
  ;; Org route: with no style named, oc-csl falls back to the file in
  ;; org-cite-csl--fallback-style-file (oc-csl.el, org-cite-csl--style-file).
  (with-eval-after-load 'oc-csl
    (unless (boundp 'org-cite-csl--fallback-style-file)
      (error "oc-csl has no default style to replace"))
    (setq org-cite-csl--fallback-style-file haozeke-default-csl-file)
    (setq org-cite-csl-styles-dir
          (file-name-directory haozeke-default-csl-file))
    (let ((locales (expand-file-name "setup/.csl-locales" haozeke-site-root)))
      (dolist (name '("locales-en-US.xml" "locales-de-DE.xml"))
        (unless (file-exists-p (expand-file-name name locales))
          (error "rg-csl: CSL locales are missing %s in %s. Run scripts/fetch-csl-styles.sh"
                 name locales)))
      (setq org-cite-csl-locales-dir locales))
    (advice-add 'org-cite-csl--style-file :override #'rg-csl-oc-style-file))
  ;; Pandoc route: default-csl.lua copies the metadata field default-csl
  ;; into csl unless the post has one, before --citeproc reads it.
  ;; The paths are stored above. This form runs after the let ends, when
  ;; ox-hugo first loads the Pandoc library.
  (with-eval-after-load 'ox-hugo-pandoc-cite
    (let ((new haozeke-default-csl-pandoc-args)
          (args org-hugo-pandoc-cite-pandoc-args-list))
      (unless (member (car new) args)
        (unless (member "--citeproc" args)
          (error "ox-hugo's Pandoc arguments have no --citeproc"))
        (setq org-hugo-pandoc-cite-pandoc-args-list
              (append (seq-take-while (lambda (x) (not (equal x "--citeproc")))
                                      args)
                      new
                      (member "--citeproc" args)))))
    (advice-add 'org-hugo-pandoc-cite--parse-citations :around
                #'rg-csl-with-document-language)
    (advice-add 'org-hugo-pandoc-cite--run-pandoc :before
                #'rg-csl-rewrite-pandoc-file)
    (advice-add 'org-hugo-pandoc-cite--run-pandoc :around
                #'rg-csl-restore-pandoc-file)
    (advice-add 'org-hugo-pandoc-cite--fix-pandoc-output :around
                #'rg-fix-pandoc-output-around))
  (advice-add 'org-hugo-body-filter :around #'haozeke-add-cite-bib-front-matter))
;; Pandoc writes a table with long rows in a form that only Pandoc reads, unless
;; pipe tables are the only ones that it may write.  It also escapes the brackets
;; of links to other posts, and ox-hugo only finds those that are on one line.
;; The options of code blocks, such as their titles, need a filter of their own.
(defconst rg-code-options-filter
  (expand-file-name "code-options.lua" (file-name-directory load-file-name))
  "The Lua filter that keeps the options of code blocks.")
(defun rg-unescape-wrapped-links (args)
  "Unescape links to posts in the Pandoc output, the first of ARGS.
Pandoc may have broken the text of such a link over several lines."
  (cons (replace-regexp-in-string
         "\\\\\\[\\([^][]+\\)\\\\\\]({{" "[\\1]({{" (car args) t)
        (cdr args)))
(with-eval-after-load 'ox-hugo-pandoc-cite
  (setq org-hugo-pandoc-cite-pandoc-args-list
        (append
         (mapcar (lambda (arg)
                   (if (string-prefix-p "markdown-" arg)
                       (concat arg "-multiline_tables-grid_tables")
                     arg))
                 org-hugo-pandoc-cite-pandoc-args-list)
         (list (concat "--lua-filter=" rg-code-options-filter))))
  (advice-add 'org-hugo-pandoc-cite--fix-pandoc-output
              :filter-args #'rg-unescape-wrapped-links))
;; Some sane settings
(setq-default require-final-newline t)
(setq-default indent-tabs-mode nil)
(setq-default make-backup-files nil)

;; Enable debug on error, including `user-error'.
(setq debug-ignored-errors (remq 'user-error debug-ignored-errors))
(setq debug-on-error t)

(defun org-hugo-export-all-wim-to-md ()
  (org-hugo-export-wim-to-md :all-subtrees nil nil :noerror))

(defun rg-export-file (file)
  "Export Org FILE to Hugo Markdown with Org element cache verified active."
  (unless (and (stringp file) (not (string-empty-p file)) (file-readable-p file))
    (error "Org source file is not readable: %S" file))
  (setq org-element-use-cache t)
  (let ((buf (find-file-noselect file)))
    (unwind-protect
        (with-current-buffer buf
          (unless (derived-mode-p 'org-mode)
            (org-mode))
          (org-element-cache-reset)
          (unless (if (fboundp 'org-element--cache-active-p)
                      (org-element--cache-active-p)
                    (and org-element-use-cache org-element--cache))
            (error "Org element cache failed to initialize for %s (mode: %s)"
                   file major-mode))
          (org-hugo-export-all-wim-to-md))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

;; Allow setting few vars in Local Variables in the test files.
(put 'org-hugo-auto-set-lastmod 'safe-local-variable 'booleanp)
(put 'org-hugo-suppress-lastmod-period 'safe-local-variable 'floatp)

(with-eval-after-load 'org
  ;; Allow multiple line Org emphasis markup
  ;; http://emacs.stackexchange.com/a/13828/115
  (setcar (nthcdr 4 org-emphasis-regexp-components) 20) ;Up to 20 lines, default is just 1
  ;; Below is needed to apply the modified `org-emphasis-regexp-components'
  ;; settings from above.
  (org-set-emph-re 'org-emphasis-regexp-components org-emphasis-regexp-components)

  ;; Prevent prompts like:
  ;;   Non-existent agenda file
  (defun org-check-agenda-file (file))

  (let (ob-lang-alist)
    (add-to-list 'ob-lang-alist '(emacs-lisp . t))
    (add-to-list 'ob-lang-alist '(org . t))
    (add-to-list 'ob-lang-alist '(R . t))
    (org-babel-do-load-languages 'org-babel-load-languages ob-lang-alist))

  ;; Support `.Rorg` files with `# -*- ... Mode: POLY-ORG -*-` in batch export
  ;; without polymode installed (prevents `fundamental-mode` fallback and Org
  ;; 9.7+ `Cache must be active` export errors).
  (add-to-list 'auto-mode-alist '("\\.Rorg\\'" . org-mode))
  (unless (fboundp 'poly-org-mode)
    (defalias 'poly-org-mode #'org-mode))

  (with-eval-after-load 'ob-core
    (defun ox-hugo-org-confirm-babel-evaluate-fn (lang body)
      "Mark `org' as a safe language for ox-hugo tests and docs."
      (let* ((ob-enabled-langs '("org"))
             (ob-enabled-langs-re (regexp-opt ob-enabled-langs 'words))
             (unsafe t)) ;Set the return value `unsafe' to t by default
        (when (string-match-p ob-enabled-langs-re lang)
          (setq unsafe nil))
        unsafe))
    (setq org-confirm-babel-evaluate #'ox-hugo-org-confirm-babel-evaluate-fn))

  (with-eval-after-load 'ox
    (setq org-export-headline-levels 4))) ;default is 3

;; Talks keep the embed code that Speaker Deck hands out.  It is a script, which
;; the Content-Security-Policy in static/_headers blocks, and all it does is add
;; a frame with the player.  Export that frame instead.
(defun rg-speakerdeck-frames (tree _backend info)
  "Replace each Speaker Deck script in TREE with the frame that it adds.
The headings above the script and the title in INFO name the frame."
  (org-element-map tree 'export-block
    (lambda (block)
      (let ((code (org-element-property :value block)))
        (when (string-match
               (concat "data-id=\"\\([0-9a-f]+\\)\" data-ratio=\"\\([0-9.]+\\)\""
                       " src=\"//speakerdeck\\.com/assets/embed\\.js\"")
               code)
          (let ((id (match-string 1 code))
                (ratio (match-string 2 code))
                (names (append (delq nil (mapcar (lambda (parent)
                                                   (org-element-property :raw-value parent))
                                                 (org-element-lineage block)))
                               (list (org-element-interpret-data (plist-get info :title))))))
            (org-element-put-property
             block :value
             (format (concat "<iframe src=\"https://speakerdeck.com/player/%s\" title=\"%s\""
                             " style=\"width: 100%%; aspect-ratio: %s; border: 0\""
                             " loading=\"lazy\" allowfullscreen></iframe>\n")
                     id
                     (string-replace "\"" "&quot;"
                                     (org-html-encode-plain-text (string-join names ", ")))
                     ratio)))))))
  tree)
(add-to-list 'org-export-filter-parse-tree-functions #'rg-speakerdeck-frames)

;; Org parses captions as keywords. Only the text of a figure caption
;; needs to admit the footnote references we use in the surrounding prose.
(defun rg-caption-notes (tree _backend _info)
  "Parse named footnote references in the figure captions of TREE."
  (org-element-map tree 'paragraph
    (lambda (paragraph)
      (dolist (line (org-element-property :caption paragraph))
        (setcar line
                (cl-mapcan
                 (lambda (part)
                   (if (and (stringp part) (string-match-p "\\[fn:[[:alnum:]_-]+\\]" part))
                       (org-element-parse-secondary-string part '(footnote-reference) paragraph)
                     (list part)))
                 (car line))))))
  tree)
(add-to-list 'org-export-filter-parse-tree-functions #'rg-caption-notes)

(unless (fboundp 'org-hugo-auto-export-mode)
  (defun org-hugo-auto-export-mode () nil))
(provide 'setup-ox-hugo)
;;; setup-ox-hugo.el ends here
