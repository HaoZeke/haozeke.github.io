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
;; Prefer the in-tree exporter (Org 9.7+ same-file cross-post link fix) over the
;; MELPA copy until upstream merges. MELPA still supplies ox-blackfriday and
;; companions; this reloads only ox-hugo.el.
(let ((vendor-ox-hugo (expand-file-name "vendor/ox-hugo.el"
                                        (file-name-directory load-file-name))))
  (when (file-exists-p vendor-ox-hugo)
    (load vendor-ox-hugo nil 'nomessage)))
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
;; The default CSL style, one setting for both citation routes: the file
;; name of a style in content-org/biblio/csl/. To switch the whole site,
;; change this one line. A post can still name its own style with
;; #+cite_export: ookcite STYLE.csl (Org route) or :csl STYLE in its front
;; matter (Pandoc route).
;; The current style is Chicago author-date with every author named in
;; full, instead of a repeated-author dash.
(defvar rg-default-csl-style "chicago-author-date-full-names.csl"
  "File name, in content-org/biblio/csl/, of the default CSL style.")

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
The Hugo bibliography partial reads that list and does not print it."
  (cond
   ((or (null text) (null files)) text)
   ((string-match "\\`---\n\\(?:.*\n\\)*?cite_bib:" text) text)
   ((string-match "\\`---\n\\(\\(?:.*\n\\)*?\\)\\(---\n\\)" text)
    (let ((line (concat "cite_bib: ["
                        (mapconcat (lambda (file) (format "%S" file))
                                   files ", ")
                        "]\n")))
      (concat (substring text 0 (match-end 1))
              line
              (substring text (match-beginning 2)))))
   (t text)))

(defun haozeke-add-cite-bib-front-matter (orig-fun body backend info)
  "Record the bibliography files this post exported.
ORIG-FUN is `org-hugo-body-filter'. BODY, BACKEND and INFO are
its arguments. Pandoc posts are rewritten from `org-hugo--fm'
after this filter returns, so that copy is updated too."
  (let ((out (funcall orig-fun body backend info))
        (files (haozeke-cite-bibliography-files info)))
    (when files
      (setq org-hugo--fm (haozeke-insert-cite-bib org-hugo--fm files))
      (setq out (haozeke-insert-cite-bib out files)))
    out))

(let* ((setup-dir (file-name-directory load-file-name))
       (vendor-ookcite (expand-file-name "vendor/ookcite" setup-dir))
       (default-csl (expand-file-name
                     rg-default-csl-style
                     (expand-file-name "../content-org/biblio/csl/"
                                       setup-dir))))
  (setq haozeke-site-root (expand-file-name ".." setup-dir))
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
    (setq org-cite-csl--fallback-style-file haozeke-default-csl-file))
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
                      (member "--citeproc" args))))))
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

(unless (fboundp 'org-hugo-auto-export-mode)
  (defun org-hugo-auto-export-mode () nil))
(provide 'setup-ox-hugo)
;;; setup-ox-hugo.el ends here
