;;; cite-match.el --- match data, bracket unescape, and style export

;;; Commentary:

;; Load setup/setup-ox-hugo.el first, then this file, then
;; ert-run-tests-batch-and-exit. npm test does that. The export
;; cases write under a temporary directory and are not part of the
;; site tree.

;;; Code:

(require 'ert)
(setq debug-on-error nil)
(defun ask-user-about-supersession-threat (_file))

(defvar rg-cite-roundc-dir nil
  "Directory for export fixtures. Set to a temporary directory.")

(defvar rg-cite-roundc-made nil
  "The temporary directory this file made, or nil.")

(defun rg-cite-roundc-cleanup ()
  "Delete the temporary directory this file made, and no other."
  (when (and rg-cite-roundc-made (file-directory-p rg-cite-roundc-made))
    (delete-directory rg-cite-roundc-made t)))

(add-hook 'kill-emacs-hook #'rg-cite-roundc-cleanup)

(defun rg-cite-roundc-body (file)
  "Return the markdown body of FILE, after the closing front matter.
Ox-hugo writes either YAML or TOML fences."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (unless (looking-at "\\(?:---\\|\\+\\+\\+\\)\n")
      (error "no front matter in %s" file))
    (forward-line 1)
    (unless (re-search-forward "^\\(?:---\\|\\+\\+\\+\\)\n" nil t)
      (error "front matter does not close in %s" file))
    (buffer-substring-no-properties (point) (point-max))))

(defun rg-cite-roundc-style (file)
  "Return the csl or citation-style scalar in FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (unless (re-search-forward "^\\(?:csl\\|citation-style\\):[ \t]*\\(.+\\)$" nil t)
      (error "no style line in %s" file))
    (let ((raw (match-string 1)))
      (when (and (>= (length raw) 2)
                 (eq (aref raw 0) ?\")
                 (eq (aref raw (1- (length raw))) ?\"))
        (setq raw (substring raw 1 -1)))
      raw)))

(defun rg-cite-roundc-write (name route style sentence)
  "Write an Org fixture NAME for ROUTE, STYLE and SENTENCE.
ROUTE is pandoc or org. STYLE nil uses the site default."
  (let ((file (expand-file-name (concat name ".org") rg-cite-roundc-dir))
        (bib (expand-file-name "works.bib" rg-cite-roundc-dir)))
    (with-temp-file file
      (insert (format "#+title: %s\n#+author: Rohit Goswami\n#+date: 2026-12-20\n" name))
      (insert (format "#+hugo_base_dir: %s\n#+hugo_section: posts\n#+options: toc:nil num:nil\n"
                      (expand-file-name "out" rg-cite-roundc-dir)))
      (insert (format "#+bibliography: %s\n" bib))
      (cond
       ((eq route 'pandoc)
        (insert "#+hugo_pandoc_citations: t\n")
        (when style
          (insert (format "#+hugo_custom_front_matter: :%s %s\n"
                          (car style) (cdr style)))))
       ((eq route 'org)
        (insert (format "#+cite_export: ookcite%s\n"
                        (if style (concat " " style) ""))))
       (t (error "unknown route %s" route)))
      (insert "\n")
      (insert sentence)
      (when (eq route 'org)
        (insert "\n\n#+print_bibliography:\n")))
    file))

(defun rg-cite-roundc-export (name route style sentence)
  "Export one fixture and return its markdown path."
  (let ((org (rg-cite-roundc-write name route style sentence)))
    (with-current-buffer (find-file-noselect org)
      (org-hugo-export-all-wim-to-md)
      (kill-buffer))
    (expand-file-name (concat "content/posts/" name ".md")
                      (expand-file-name "out" rg-cite-roundc-dir))))

(ert-deftest rg-csl-rewrite-keeps-match-data-and-body ()
  (let ((file (make-temp-file "rg-csl" nil ".md"))
        (body "Body stays whole.\n"))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert "---\ncsl: \"ieee.csl\"\n---\n" body))
          (string-match "x" "x")
          (let ((before (match-data)))
            (rg-csl-rewrite-pandoc-file file)
            (should (equal (match-data) before)))
          (let ((text (with-temp-buffer
                        (insert-file-contents file)
                        (buffer-string))))
            (should (equal (rg-cite-roundc-body file) body))
            (should-not (string-match-p "^sl\"" (rg-cite-roundc-body file)))
            (should (file-name-absolute-p (rg-cite-roundc-style file)))
            (should (file-exists-p (rg-cite-roundc-style file)))
            (should (string-match-p "ieee\\.csl\\'" (rg-cite-roundc-style file)))
            (should (string-prefix-p "---\n" text))))
      (delete-file file))))

(ert-deftest rg-csl-resolve-keeps-match-data ()
  (string-match "x" "x")
  (let ((before (match-data))
        (path (rg-csl-resolve "apa")))
    (should (equal (match-data) before))
    (should (file-name-absolute-p path))
    (should (file-exists-p path))))

(ert-deftest haozeke-insert-cite-bib-keeps-match-data-and-body ()
  (string-match "x" "x")
  (let* ((before (match-data))
         (text "---\ntitle: T\n---\nThe body stays.\n")
         (out (haozeke-insert-cite-bib text '("content-org/biblio/Website.bib"))))
    (should (equal (match-data) before))
    (should (string-prefix-p "---\ntitle: T\ncite_bib: [\"content-org/biblio/Website.bib\"]\n---\nThe body stays.\n" out))))

(ert-deftest rg-unescape-square-brackets-pairs ()
  (should (equal (rg-unescape-square-brackets "See [\\[1\\]](#ref-workA).")
                 "See [[1]](#ref-workA)."))
  (should (equal (rg-unescape-square-brackets
                  "See [\\[1\\]](#ref-workA) and [\\[2\\]](#ref-workB).")
                 "See [[1]](#ref-workA) and [[2]](#ref-workB)."))
  ;; The pair holds two backslash characters. They are inserted as text.
  (should (equal (rg-unescape-square-brackets "Keep [\\[a\\\\b\\]] here.")
                 "Keep [[a\\\\b]] here."))
  ;; A display-math pair is the same spelling, so it is unescaped too.
  (should (equal (rg-unescape-square-brackets "\\[E = mc^2\\]")
                 "[E = mc^2]"))
  (should (equal (rg-unescape-square-brackets "A lone \\[ stays.")
                 "A lone \\[ stays."))
  ;; Pandoc wraps a long org link and puts one backslash before each
  ;; bracket. The pair may sit on two lines. Dropping that backslash
  ;; leaves a markdown link.
  (should (equal (rg-unescape-square-brackets
                  "in \\[a\nprevious post\\]({{< relref \"cython-derivedtype-f2py\" >}})")
                 "in [a\nprevious post]({{< relref \"cython-derivedtype-f2py\" >}})"))
  (string-match "x" "x")
  (let ((before (match-data)))
    (rg-unescape-square-brackets "See [\\[1\\]](#ref-workA).")
    (should (equal (match-data) before))))

(ert-deftest rg-advised-fix-accepts-two-links ()
  (require 'ox-hugo-pandoc-cite)
  (let ((lib (replace-regexp-in-string
              "\\.elc\\'" ".el" (locate-library "ox-hugo-pandoc-cite"))))
    (with-temp-buffer
      (insert-file-contents lib)
      (should (re-search-forward
               "(defun org-hugo-pandoc-cite--fix-pandoc-output (content loffset info)"
               nil t))))
  (let ((out (org-hugo-pandoc-cite--fix-pandoc-output
              "See [\\[1\\]](#ref-workA) and [\\[2\\]](#ref-workB)."
              1 '(:hugo-goldmark t))))
    (should (stringp out))
    (should (string-match-p "\\[1\\]" out))
    (should (string-match-p "\\[2\\]" out)))
  (let ((n 0))
    ;; The site's wrapped-link advice and this series' bracket advice both
    ;; sit on this function.
    (advice-mapc (lambda (&rest _) (setq n (1+ n)))
                 'org-hugo-pandoc-cite--fix-pandoc-output)
    (should (= n 2))
    (advice-add 'org-hugo-pandoc-cite--fix-pandoc-output :around
                #'rg-fix-pandoc-output-around)
    (setq n 0)
    (advice-mapc (lambda (&rest _) (setq n (1+ n)))
                 'org-hugo-pandoc-cite--fix-pandoc-output)
    (should (= n 2))))

(ert-deftest rg-hide-square-brackets-leaves-no-pair ()
  "The upstream step needs a backslash, a bracket, text, a backslash, a bracket."
  (dolist (text (list "\\[E = mc\\^2\\]"
                      "\\\\\\[E = mc\\^2\\\\\\]"
                      "\\\\\\[E = mc + 2\\\\\\]"
                      "\\\\[E = mc\\^2\\\\]"
                      "See [\\[1\\]](#ref-workA) and [\\[2\\]](#ref-workB)."
                      "See [\\[1\\]](#ref-workA) and \\\\\\[E = mc\\^2\\\\\\] here."))
    (let ((hidden (rg-hide-square-brackets text)))
      (should-not (string-match-p "\\\\\\[.+\\\\\\]" hidden))
      (should (equal (rg-show-square-brackets hidden)
                     (rg-unescape-square-brackets text)))))
  (string-match "x" "x")
  (let ((before (match-data)))
    (rg-hide-square-brackets "See [\\[1\\]](#ref-workA).")
    (rg-show-square-brackets "x")
    (should (equal (match-data) before))))

(ert-deftest rg-advised-fix-accepts-display-math ()
  "Each spelling of a one-line display equation passes through whole."
  (require 'ox-hugo-pandoc-cite)
  (let ((marks (concat "[" rg-bracket-mark-open rg-bracket-mark-close "]")))
    (dolist (case (list
                   ;; Pandoc writes three backslashes before each bracket.
                   (cons "\\\\\\[E = mc\\^2\\\\\\]" "\\\\[E = mc\\^2\\\\]")
                   (cons "\\\\\\[E = mc + 2\\\\\\]" "\\\\[E = mc + 2\\\\]")
                   ;; One backslash before each bracket.
                   (cons "\\[E = mc\\^2\\]" "[E = mc\\^2]")
                   (cons "\\[E = mc + 2\\]" "[E = mc + 2]")
                   ;; Two backslashes before each bracket.
                   (cons "\\\\[E = mc\\^2\\\\]" "\\[E = mc\\^2\\]")
                   ;; A citation link and an equation on one line.
                   (cons "See [\\[1\\]](#ref-workA) and \\\\\\[E = mc\\^2\\\\\\]."
                         "See [[1]](#ref-workA) and \\\\[E = mc\\^2\\\\].")
                   ;; Two citation links and an equation on one line.
                   (cons (concat "[\\[1\\]](#ref-workA) [\\[2\\]](#ref-workB)"
                                 " \\\\\\[E = mc\\^2\\\\\\]")
                         "[[1]](#ref-workA) [[2]](#ref-workB) \\\\[E = mc\\^2\\\\]")
                   ;; The body holds an escaped pair, so the outer pair
                   ;; must keep both of its backslashes.
                   (cons "\\\\\\[a\\[i\\]\\\\\\]" "\\\\[a[i]\\\\]")
                   ;; Inner brackets with no backslash stay plain.
                   (cons "\\\\\\[a[i]\\\\\\]" "\\\\[a[i]\\\\]")))
      (let ((out (org-hugo-pandoc-cite--fix-pandoc-output
                  (car case) 1 '(:hugo-goldmark t))))
        (should (equal out (cdr case)))
        (should-not (string-match-p marks out))))))

(ert-deftest rg-display-math-with-a-citation-exports ()
  "A one-line display equation next to a citation exports on the Pandoc route."
  (rg-cite-roundc-prepare)
  (dolist (case '(("math-dollars" nil "See [@workA].\n\n$$E = mc + 2$$\n")
                  ("math-caret" nil "See [@workA].\n\n$$E = mc^2$$\n")
                  ("math-apa" ("csl" . "apa") "See [@workA].\n\n$$E = mc^2$$\n")
                  ("math-bracket" nil "See [@workA].\n\n\\[E = mc + 2\\]\n")
                  ("math-two-cites" nil
                   "See [@workA] and [@workB].\n\n$$E = mc^2$$\n")
                  ("math-nested-brackets" nil
                   "See [@workA].\n\n\\[a[i]\\]\n")
                  ("math-nested-escaped" nil
                   "See [@workA].\n\n\\[a\\[i\\]\\]\n")))
    (let ((body (rg-cite-roundc-body
                 (rg-cite-roundc-export (nth 0 case) 'pandoc (nth 1 case)
                                        (nth 2 case)))))
      (message "MATH %s\n%s" (nth 0 case) body)
      (cond
       ((string-equal (nth 0 case) "math-nested-brackets")
        ;; Pandoc hands three backslash bytes on each side and one
        ;; before each inner bracket. The markdown keeps two and zero.
        (should (string-search "\\\\[a[i]\\\\]" body))
        (should-not (string-search "\\\\[a[i]\\]" body)))
       ((string-equal (nth 0 case) "math-nested-escaped")
        ;; The org line already escapes the inner brackets, so Pandoc
        ;; hands three backslash bytes on every bracket. Two remain.
        (should (string-search "\\\\[a\\\\[i\\\\]\\\\]" body))
        (should-not (string-search "\\\\[a\\\\[i\\]\\\\]" body)))
       (t
        (should (string-match-p "E = mc" body))))
      (should-not (string-match-p "[\xE000\xE001]" body)))))

(defun rg-cite-roundc-prepare ()
  "Create the fixture directory and a three-work bibliography."
  (unless rg-cite-roundc-dir
    (setq rg-cite-roundc-made (make-temp-file "cite-match-" t))
    (setq rg-cite-roundc-dir rg-cite-roundc-made))
  (make-directory rg-cite-roundc-dir t)
  (make-directory (expand-file-name "out" rg-cite-roundc-dir) t)
  (with-temp-file (expand-file-name "works.bib" rg-cite-roundc-dir)
    (insert "@article{workA,\n  title = {Alpha},\n  author = {Lovelace, Ada},\n  year = {2020},\n  doi = {10.1000/aaa},\n}\n")
    (insert "@article{workB,\n  title = {Beta},\n  author = {Hopper, Grace},\n  year = {2021},\n  doi = {10.1000/bbb},\n}\n")
    (insert "@article{workC,\n  title = {Gamma},\n  author = {Hamilton, Margaret},\n  year = {2022},\n  doi = {10.1000/ccc},\n}\n")))

(defun rg-cite-roundc-same-body (name key raw)
  "Export NAME with KEY set to RAW, and again with the absolute file.
The two bodies must match, and no body line may start with a cut tail."
  (let* ((path (rg-csl-resolve (rg-csl--yaml-scalar raw)))
         (sentence "See [@workA] and [@workB].\n")
         (md (rg-cite-roundc-export name 'pandoc (cons key raw) sentence))
         (body (rg-cite-roundc-body md))
         (abs (rg-cite-roundc-export (concat name "-abs") 'pandoc
                                     (cons key (format "%S" path))
                                     sentence)))
    (should (file-name-absolute-p path))
    (should (file-exists-p path))
    (should (equal body (rg-cite-roundc-body abs)))
    (should-not (string-match-p "^sl\"\\|^re\"\\|^ns\"\\|^te\"" body))
    (message "STYLE %s %s" name path)
    md))

(ert-deftest rg-pandoc-style-rewrite-leaves-the-body ()
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-same-body "ieee-quoted" "csl" "\"ieee.csl\"")
  (rg-cite-roundc-same-body "ieee-plain" "csl" "ieee.csl")
  (rg-cite-roundc-same-body "apa-quoted" "csl" "\"apa\"")
  (rg-cite-roundc-same-body "apa-plain" "csl" "apa")
  (rg-cite-roundc-same-body "nature-quoted" "csl" "\"nature\"")
  (rg-cite-roundc-same-body "nature-plain" "csl" "nature")
  (rg-cite-roundc-same-body "cite-style-quoted" "citation-style" "\"nature\"")
  (rg-cite-roundc-same-body "cite-style-plain" "citation-style" "nature"))

(ert-deftest rg-numeric-links-on-one-line ()
  (rg-cite-roundc-prepare)
  (dolist (case '(("two" "See [@workA] and [@workB].\n" "\\[1\\]" "\\[2\\]")
                  ("three" "See [@workA], [@workB], and [@workC].\n" "\\[1\\]" "\\[3\\]")
                  ("start" "[@workA] opens the sentence.\n" "\\[1\\]" nil)
                  ("end" "The sentence closes on [@workA].\n" "\\[1\\]" nil)
                  ("list" "- One item cites [@workA] and [@workB].\n" "\\[1\\]" "\\[2\\]")))
    (let* ((md (rg-cite-roundc-export (concat "num-" (nth 0 case)) 'pandoc nil (nth 1 case)))
           (body (rg-cite-roundc-body md)))
      (message "NUM %s\n%s" (nth 0 case) body)
      (should (string-match-p (nth 2 case) body))
      (when (nth 3 case)
        (should (string-match-p (nth 3 case) body))))))

(ert-deftest rg-author-date-two-cites-export ()
  (rg-cite-roundc-prepare)
  (let ((sentence "See [@workA] and [@workB].\n"))
    (dolist (style '(("apa" "csl" "apa")
                     ("chicago" "csl" "chicago-author-date")))
      (let ((body (rg-cite-roundc-body
                   (rg-cite-roundc-export
                    (concat "pandoc-" (nth 0 style))
                    'pandoc
                    (cons (nth 1 style) (nth 2 style))
                    sentence))))
        (message "AUTHORDATE %s\n%s" (nth 0 style) body)
        (should (string-match-p "Lovelace" body))))))

(ert-deftest rg-style-matrix-both-routes ()
  "default, apa, nature, nature-communications, chicago, ieee, missing."
  (rg-cite-roundc-prepare)
  (let ((sentence "See [@workA] and [@workB].\n")
        (org-sentence "See [cite:@workA;@workB].\n"))
    (let ((body (rg-cite-roundc-body (rg-cite-roundc-export "one-default" 'pandoc nil sentence))))
      (message "MATRIX pandoc default\n%s" body)
      (should (string-match-p "Ada Lovelace" body))
      (should (string-match-p "\\[1\\]" body)))
    (let ((body (rg-cite-roundc-body (rg-cite-roundc-export "org-default" 'org nil org-sentence))))
      (message "MATRIX org default\n%s" body)
      (should (string-match-p "Ada Lovelace" body))
      (should (string-match-p "\\[1\\]" body)))
    (let ((ieee (rg-cite-roundc-body
                 (rg-cite-roundc-export "one-ieee" 'pandoc '("csl" . "ieee.csl") sentence))))
      (message "MATRIX one-ieee\n%s" ieee)
      (should (string-match-p "A\\. Lovelace" ieee))
      (should-not (string-match-p "Ada Lovelace" ieee)))
    (dolist (style '("apa" "nature" "nature-communications" "chicago-author-date"))
      (let ((pandoc (rg-cite-roundc-body
                     (rg-cite-roundc-export (concat "pandoc-" style) 'pandoc
                                            (cons "csl" style) sentence)))
            (org (rg-cite-roundc-body
                  (rg-cite-roundc-export (concat "org-" style) 'org style org-sentence))))
        (message "MATRIX pandoc %s\n%s" style pandoc)
        (message "MATRIX org %s\n%s" style org)
        (should (string-match-p "Lovelace" pandoc))
        (should (string-match-p "Lovelace" org))))
    (let ((nature (rg-cite-roundc-body
                   (rg-cite-roundc-export "nature-pandoc" 'pandoc '("csl" . "nature") sentence)))
          (ncomm (rg-cite-roundc-body
                  (rg-cite-roundc-export "ncomm-pandoc" 'pandoc
                                         '("csl" . "nature-communications") sentence))))
      (should (equal nature ncomm)))
    (let ((chicago (rg-cite-roundc-body
                    (rg-cite-roundc-export "sentence-chicago" 'pandoc
                                           '("csl" . "chicago-author-date") sentence))))
      (message "MATRIX sentence-chicago\n%s" chicago)
      (should (string-match-p "Lovelace, Ada" chicago))
      (should (string-match-p "https://doi.org/" chicago)))
    (dolist (route '(pandoc org))
      (let ((file (rg-cite-roundc-write (format "missing-id-%s" route) route
                                        (if (eq route 'pandoc)
                                            '("csl" . "not-a-real-style-zzz")
                                          "not-a-real-style-zzz")
                                        (if (eq route 'pandoc) sentence org-sentence))))
        (condition-case err
            (progn
              (with-current-buffer (find-file-noselect file)
                (org-hugo-export-all-wim-to-md)
                (kill-buffer))
              (error "missing id exported on %s" route))
          (error
           (should (string-match-p "rg-csl:" (error-message-string err)))))))))

(defun rg-cite-roundc-extra-bib ()
  "Add an article with a month and an edited chapter to the fixture."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "works.bib" rg-cite-roundc-dir))
    (goto-char (point-max))
    (insert "@article{workD,\n  title = {Delta},\n  author = {Lovelace, Ada and Hopper, Grace},\n  journal = {Notes},\n  year = {2023},\n  month = mar,\n}\n")
    (insert "@incollection{workE,\n  title = {Epsilon},\n  author = {Lovelace, Ada and Hopper, Grace},\n  editor = {Hamilton, Margaret},\n  booktitle = {Notes},\n  year = {2023},\n}\n")
    (write-region (point-min) (point-max)
                  (expand-file-name "works.bib" rg-cite-roundc-dir) nil 'silent)))

(defun rg-cite-roundc-locale-p (style)
  "Non-nil when resolving STYLE kept a German default-locale."
  (let ((resolved (rg-csl-resolve style)))
    (with-temp-buffer
      (insert-file-contents resolved)
      (goto-char (point-min))
      (and (re-search-forward "<style\\b[^>]*default-locale=\"de-DE\"" nil t)
           (progn
             (goto-char (point-min))
             (not (re-search-forward "independent-parent" nil t)))))))

(ert-deftest rg-note-marker-is-removed-after-ox-hugo ()
  "The note marker and the References heading ox-hugo adds are not published.
Goldmark leaves the marker whole. The older renderer inserts an empty
div inside the marker, because its regexp matches only the opening tag."
  (require 'ox-hugo-pandoc-cite)
  (let ((note (concat "See the note.[^fn:1]\n\n"
                      "[^fn:1]: Ada Lovelace und Grace Hopper.\n\n"
                      rg-csl--note-marker "\n")))
    (dolist (goldmark '(t nil))
      (let ((out (org-hugo-pandoc-cite--fix-pandoc-output
                  note 1 (list :hugo-goldmark goldmark))))
        (should (string-match-p "\\[\\^fn:1\\]" out))
        (should (string-match-p "Ada Lovelace" out))
        (should-not (string-match-p "data-rg-note-style" out))
        (should-not (string-match-p "{#references}" out))
        (should-not (string-match-p "<div></div>" out))
        (should-not (string-match-p "id=\"refs\"" out))))))


(ert-deftest rg-dependent-style-keeps-its-locale ()
  "A German dependent style stays German on both citation routes."
  (should (rg-cite-roundc-locale-p "publizistik"))
  (should (rg-cite-roundc-locale-p "abi-technik"))
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (let ((pandoc (rg-cite-roundc-body
                 (rg-cite-roundc-export "dep-pandoc" 'pandoc
                                        '("csl" . "publizistik")
                                        "See [@workE].\n")))
        (org (rg-cite-roundc-body
              (rg-cite-roundc-export "dep-org" 'org "publizistik"
                                     "See [cite:@workE].\n"))))
    (message "DEP pandoc\n%s" pandoc)
    (message "DEP org\n%s" org)
    (dolist (body (list pandoc org))
      (should (string-match-p " und " body))
      (should (string-match-p "Hrsg" body))
      (should-not (string-match-p " and " body))
      (should-not (string-match-p "Ed\\." body)))))

(defun rg-cite-note-page-should (text)
  "Assert TEXT keeps a German note and publishes neither marker nor path."
  (let ((body (with-temp-buffer
                (insert text)
                (goto-char (point-min))
                (unless (looking-at "\\(?:---\\|\\+\\+\\+\\)\n")
                  (error "no front matter"))
                (forward-line 1)
                (re-search-forward "^\\(?:---\\|\\+\\+\\+\\)\n")
                (buffer-substring-no-properties (point) (point-max)))))
    (should-not (string-match-p "\\[@workD\\]" body))
    (should (string-match-p "\\[\\^fn:" body))
    (should (string-match-p " und " body))
    (should (string-match-p "März" body))
    (should-not (string-match-p "March" body))
    (should-not (string-match-p "data-rg-note-style" text))
    (should-not (string-match-p "{#references}" text))
    (should-not (string-match-p (regexp-quote haozeke-site-root) text))))

(ert-deftest rg-note-style-reaches-pandoc-page ()
  "A note style on the Pandoc route becomes footnotes, without the marker.
The published file does not keep the absolute style path Pandoc read."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (let ((text (with-temp-buffer
                (insert-file-contents
                 (rg-cite-roundc-export "note-pandoc" 'pandoc
                                        '("csl" . "abi-technik")
                                        "See [@workD].\n"))
                (buffer-string))))
    (message "NOTE pandoc\n%s" text)
    (rg-cite-note-page-should text))
  (let ((org (rg-cite-roundc-write "note-yaml" 'pandoc '("csl" . "abi-technik")
                                   "See [@workD].\n")))
    (with-temp-buffer
      (insert-file-contents org)
      (goto-char (point-min))
      (insert "#+hugo_front_matter_format: yaml\n")
      (write-region (point-min) (point-max) org nil 'silent))
    (with-current-buffer (find-file-noselect org)
      (org-hugo-export-all-wim-to-md)
      (kill-buffer))
    (let ((text (with-temp-buffer
                  (insert-file-contents
                   (expand-file-name "content/posts/note-yaml.md"
                                     (expand-file-name "out" rg-cite-roundc-dir)))
                  (buffer-string))))
      (message "NOTE yaml\n%s" text)
      (rg-cite-note-page-should text)))
  (let ((org (rg-cite-roundc-body
              (rg-cite-roundc-export "note-org" 'org "abi-technik"
                                     "See [cite:@workD].\n"))))
    (message "NOTE org\n%s" org)
    (should (string-match-p " und " org))
    (should (string-match-p "März" org))
    (should-not (string-match-p "March" org))))

(ert-deftest rg-editor-keeps-full-given-name ()
  "The default IEEE style writes an editor's given name in full."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (dolist (route '(pandoc org))
    (let ((body (rg-cite-roundc-body
                 (rg-cite-roundc-export
                  (format "editor-%s" route) route nil
                  (if (eq route 'pandoc)
                      "See [@workE].\n"
                    "See [cite:@workE].\n")))))
      (message "EDITOR %s\n%s" route body)
      (should (string-match-p "Margaret Hamilton" body))
      (should (string-match-p "Ada Lovelace" body))
      (should-not (string-match-p "M\\. Hamilton" body)))))

(ert-deftest rg-long-form-is-only-for-and ()
  "Only the term and prefers its long form.
citeproc returns the first entry of a term. A short form listed
ahead of the long form stays first for every other term. Jun. is
not the pinned short form of month 06. It differs from June so
the chosen entry is visible."
  (require 'citeproc-term)
  (let ((terms (list (citeproc-term--create :name "and" :form 'symbol :text "&")
                     (citeproc-term--create :name "and" :form 'long :text "and")
                     (citeproc-term--create :name "month-06" :form 'short :text "Jun.")
                     (citeproc-term--create :name "month-06" :form 'long :text "June"))))
    (should (equal (citeproc-term-text-from-terms "and" terms) "and"))
    (should (equal (citeproc-term-text-from-terms "month-06" terms) "Jun."))))

(ert-deftest rg-long-form-wins-in-a-style-with-french-terms ()
  "The long form of \"and\" wins when citeproc lists its symbol first.
apa.csl has French terms of its own. citeproc merges them with the
terms of the locale file, and the symbol then comes first."
  (require 'citeproc)
  (require 'oc-csl)
  (let* ((proc (citeproc-create
                (rg-csl-resolve "apa") #'ignore
                (citeproc-locale-getter-from-dir org-cite-csl-locales-dir)
                "fr"))
         (terms (citeproc-style-terms (citeproc-proc-style proc)))
         (first (seq-find (lambda (entry)
                            (equal "and" (citeproc-term-name entry)))
                          terms)))
    (should (eq (citeproc-term-form first) 'symbol))
    (should (equal (citeproc-term-text-from-terms "and" terms) "et"))))

(ert-deftest rg-exported-month-stays-short ()
  "The default IEEE style prints the short form of a month."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (dolist (route '(pandoc org))
    (let ((body (rg-cite-roundc-body
                 (rg-cite-roundc-export
                  (format "month-%s" route) route nil
                  (if (eq route 'pandoc)
                      "See [@workD].\n"
                    "See [cite:@workD].\n")))))
      (should (string-match-p "Mar\\.[[:space:]]+2023" body))
      (should-not (string-match-p "March" body)))))

(ert-deftest rg-two-names-are-joined-by-a-word ()
  "The default IEEE style joins names with the long form of \"and\".
The pinned en-US and fr-FR locales also list an ampersand for that
term. Three names use the same long form before the last name."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (with-temp-buffer
    (insert-file-contents (expand-file-name "works.bib" rg-cite-roundc-dir))
    (goto-char (point-max))
    (insert "@article{workF,\n  title = {Zeta},\n  author = {Lovelace, Ada and Hopper, Grace and Hamilton, Margaret},\n  journal = {Notes},\n  year = {2024},\n}\n")
    (write-region (point-min) (point-max)
                  (expand-file-name "works.bib" rg-cite-roundc-dir) nil 'silent))
  (dolist (route '(pandoc org))
    (let ((body (rg-cite-roundc-body
                 (rg-cite-roundc-export
                  (format "names-%s" route) route nil
                  (if (eq route 'pandoc)
                      "See [@workE].\n"
                    "See [cite:@workE].\n")))))
      (message "NAMES %s\n%s" route body)
      (should (string-match-p "Ada Lovelace and Grace Hopper" body))
      (should-not (string-match-p "&" body)))
    (let ((body (rg-cite-roundc-body
                 (rg-cite-roundc-export
                  (format "names3-%s" route) route nil
                  (if (eq route 'pandoc)
                      "See [@workF].\n"
                    "See [cite:@workF].\n")))))
      (message "NAMES3 %s\n%s" route body)
      (should (string-match-p
               "Ada Lovelace, Grace Hopper, and[[:space:]]*Margaret Hamilton"
               body))
      (should-not (string-match-p "&" body))))
  (let ((org (rg-cite-roundc-write "names-fr" 'org nil "See [cite:@workE].\n")))
    (with-temp-buffer
      (insert-file-contents org)
      (goto-char (point-min))
      (insert "#+LANGUAGE: fr\n")
      (write-region (point-min) (point-max) org nil 'silent))
    (with-current-buffer (find-file-noselect org)
      (org-hugo-export-all-wim-to-md)
      (kill-buffer))
    (let ((body (rg-cite-roundc-body
                 (expand-file-name "content/posts/names-fr.md"
                                   (expand-file-name "out" rg-cite-roundc-dir)))))
      (message "NAMES fr\n%s" body)
      (should (string-match-p "Ada Lovelace et Grace Hopper" body))
      (should-not (string-match-p "&" body)))))

(ert-deftest rg-org-route-requires-its-locale-file ()
  "The Org route stops when the style's locale file is missing.
Org's citeproc would otherwise fall back to en-US. A language-only
file is not the file citeproc reads for a regional tag."
  (let* ((dir (make-temp-file "rg-locale-" t))
         (german (expand-file-name "german.csl" dir))
         (bare (expand-file-name "bare.csl" dir))
         (plain (expand-file-name "plain.csl" dir))
         (english (expand-file-name "english.csl" dir))
         (locales (expand-file-name "locales" dir)))
    (unwind-protect
        (progn
          (make-directory locales)
          (with-temp-file german
            (insert "<style xmlns=\"http://purl.org/net/xbiblio/csl\" default-locale=\"de-DE\"></style>\n"))
          (with-temp-file bare
            (insert "<style xmlns=\"http://purl.org/net/xbiblio/csl\" default-locale=\"de\"></style>\n"))
          (with-temp-file plain
            (insert "<style xmlns=\"http://purl.org/net/xbiblio/csl\"></style>\n"))
          (with-temp-file english
            (insert "<style xmlns=\"http://purl.org/net/xbiblio/csl\" default-locale=\"en\"></style>\n"))
          (with-temp-file (expand-file-name "locales-en-US.xml" locales)
            (insert "<locale/>\n"))
          (with-temp-file (expand-file-name "locales-de.xml" locales)
            (insert "<locale/>\n"))
          (should (equal (rg-csl--style-default-locale german) "de-DE"))
          (should (equal (rg-csl--style-default-locale plain) "en-US"))
          (should (equal (rg-csl--citeproc-locale-tag "de-DE") "de-DE"))
          (should (equal (rg-csl--citeproc-locale-tag "de") "de-DE"))
          (should (equal (rg-csl--citeproc-locale-tag "en") "en-US"))
          (should (equal (rg-csl--require-org-locale plain locales) plain))
          (should (equal (rg-csl--require-org-locale english locales) english))
          (should-error (rg-csl--require-org-locale german locales))
          (should-error (rg-csl--require-org-locale bare locales))
          (with-temp-file (expand-file-name "locales-de-DE.xml" locales)
            (insert "<locale/>\n"))
          (should (equal (rg-csl--require-org-locale german locales) german))
          (should (equal (rg-csl--require-org-locale bare locales) bare))
          (should-error (rg-csl--require-org-locale plain locales "fr"))
          (should (equal (rg-csl--require-org-locale german locales "fr") german)))
      (delete-directory dir t))))

(ert-deftest rg-org-route-requires-the-document-locale ()
  "The Org route stops when the document language's locale file is missing.
A style that names no default-locale is read in that language.
citeproc would otherwise warn and publish en-US."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (let* ((locales (make-temp-file "rg-doc-locale-" t))
         (saved org-cite-csl-locales-dir)
         (org (rg-cite-roundc-write "doc-fr" 'org nil "See [cite:@workE].\n"))
         (root haozeke-site-root)
         (caught nil))
    (unwind-protect
        (progn
          (copy-file (expand-file-name "setup/.csl-locales/locales-en-US.xml" root)
                     (expand-file-name "locales-en-US.xml" locales))
          (copy-file (expand-file-name "setup/.csl-locales/locales-de-DE.xml" root)
                     (expand-file-name "locales-de-DE.xml" locales))
          (with-temp-buffer
            (insert-file-contents org)
            (goto-char (point-min))
            (insert "#+LANGUAGE: fr\n")
            (write-region (point-min) (point-max) org nil 'silent))
          (setq org-cite-csl-locales-dir locales)
          (condition-case err
              (with-current-buffer (find-file-noselect org)
                (org-hugo-export-all-wim-to-md)
                (kill-buffer))
            (error (setq caught (error-message-string err))))
          (should (and caught (string-match-p "fr-FR" caught)))
          (copy-file (expand-file-name "setup/.csl-locales/locales-fr-FR.xml" root)
                     (expand-file-name "locales-fr-FR.xml" locales))
          (with-current-buffer (find-file-noselect org)
            (org-hugo-export-all-wim-to-md)
            (kill-buffer))
          (let ((body (rg-cite-roundc-body
                       (expand-file-name "content/posts/doc-fr.md"
                                         (expand-file-name "out" rg-cite-roundc-dir)))))
            (message "DOC-FR\n%s" body)
            (should (string-match-p " et " body))
            (should (string-match-p "Éd\\." body))
            (should-not (string-match-p "Ed\\." body))))
      (setq org-cite-csl-locales-dir saved)
      (delete-directory locales t))))

(defun rg-cite-roundc-pandoc-lang (name keywords)
  "Export a Pandoc fixture NAME with KEYWORDS inserted, and return its path.
KEYWORDS is a string of Org lines, or nil."
  (let ((org (rg-cite-roundc-write name 'pandoc nil "See [@workE].\n"))
        (buf nil))
    (when keywords
      (with-temp-buffer
        (insert-file-contents org)
        (goto-char (point-min))
        (insert keywords)
        (write-region (point-min) (point-max) org nil 'silent)))
    (unwind-protect
        (progn
          (setq buf (find-file-noselect org))
          (with-current-buffer buf
            (org-hugo-export-all-wim-to-md))
          (expand-file-name (concat "content/posts/" name ".md")
                            (expand-file-name "out" rg-cite-roundc-dir)))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(ert-deftest rg-pandoc-route-requires-the-document-locale ()
  "The Pandoc route stops when the document language's locale file is missing.
Pandoc embeds its locale text and does not read the locale directory.
The YAML it reads has no lang unless this route adds one, whether
or not HUGO_WITH_LOCALE is set. A style that names a locale keeps
that locale."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (let* ((locales (make-temp-file "rg-pandoc-locale-" t))
         (saved org-cite-csl-locales-dir)
         (root haozeke-site-root)
         (caught nil))
    (unwind-protect
        (progn
          (copy-file (expand-file-name "setup/.csl-locales/locales-en-US.xml" root)
                     (expand-file-name "locales-en-US.xml" locales))
          (copy-file (expand-file-name "setup/.csl-locales/locales-de-DE.xml" root)
                     (expand-file-name "locales-de-DE.xml" locales))
          (setq org-cite-csl-locales-dir locales)
          (dolist (case '(("pandoc-fr" "#+LANGUAGE: fr\n")
                          ("pandoc-fr-flag" "#+LANGUAGE: fr\n#+hugo_with_locale: t\n")))
            (setq caught nil)
            (condition-case err
                (rg-cite-roundc-pandoc-lang (car case) (cadr case))
              (error (setq caught (error-message-string err))))
            (should (and caught (string-match-p "fr-FR" caught))))
          (let* ((org (rg-cite-roundc-write "pandoc-de" 'pandoc
                                            '("csl" . "publizistik")
                                            "See [@workE].\n")))
            (with-temp-buffer
              (insert-file-contents org)
              (goto-char (point-min))
              (insert "#+LANGUAGE: fr\n")
              (write-region (point-min) (point-max) org nil 'silent))
            (with-current-buffer (find-file-noselect org)
              (org-hugo-export-all-wim-to-md)
              (kill-buffer))
            (let ((body (rg-cite-roundc-body
                         (expand-file-name "content/posts/pandoc-de.md"
                                           (expand-file-name "out" rg-cite-roundc-dir)))))
              (message "PANDOC-DE\n%s" body)
              (should (string-match-p " und " body))
              (should (string-match-p "Hrsg" body))
              (should-not (string-match-p " et " body))
              (should-not (string-match-p "Éd\\." body))))
          (copy-file (expand-file-name "setup/.csl-locales/locales-fr-FR.xml" root)
                     (expand-file-name "locales-fr-FR.xml" locales))
          (dolist (case '(("pandoc-fr" "#+LANGUAGE: fr\n" nil)
                          ("pandoc-fr-flag" "#+LANGUAGE: fr\n#+hugo_with_locale: t\n" t)))
            (let* ((md (rg-cite-roundc-pandoc-lang (car case) (cadr case)))
                   (text (with-temp-buffer
                           (insert-file-contents md)
                           (buffer-string)))
                   (body (rg-cite-roundc-body md)))
              (message "PANDOC-FR %s\n%s" (car case) body)
              (should (string-match-p " et " body))
              (should (string-match-p "Éd\\." body))
              (should-not (string-match-p "Ed\\." body))
              (should-not (string-match-p "^lang:" text))
              (if (nth 2 case)
                  (should (string-match-p "^locale = \"fr\"" text))
                (should-not (string-match-p "^locale " text))))))
      (setq org-cite-csl-locales-dir saved)
      (delete-directory locales t))))

(defun rg-cite-roundc-assert-pandoc-lang (md conjunction &optional source-line)
  "Require MD to join the two names with CONJUNCTION.
The published file has no lang line. SOURCE-LINE, when non-nil,
stays in the body as text."
  (let ((body (rg-cite-roundc-body md))
        (text (with-temp-buffer
                (insert-file-contents md)
                (buffer-string))))
    (message "LANGUAGE %s\n%s" md body)
    (should (string-match-p (concat "Ada Lovelace" conjunction "Grace") body))
    (should-not (string-match-p "^lang:" text))
    (when source-line
      (should (string-search source-line body)))))

(ert-deftest rg-pandoc-route-reads-the-language-org-exports ()
  "The Pandoc route uses the language Org exports the post in.
A language line inside a source block is text. A language from a
setup file counts, and the last of two language lines wins.
A language keyword after the first headline is one of those lines."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (with-temp-file (expand-file-name "lang.setup" rg-cite-roundc-dir)
    (insert "#+LANGUAGE: fr\n"))
  (dolist (case '(("lang-src" "\n#+begin_src org\n#+language: fr\n#+end_src\n\n" " and " "#+language: fr")
                  ("lang-setup" "#+SETUPFILE: ./lang.setup\n" " et " nil)
                  ("lang-two" "#+LANGUAGE: fr\n#+LANGUAGE: de\n" " und " nil)))
    (rg-cite-roundc-assert-pandoc-lang
     (rg-cite-roundc-pandoc-lang (car case) (cadr case))
     (nth 2 case)
     (nth 3 case)))
  (let ((org (rg-cite-roundc-write
              "lang-after" 'pandoc nil
              (concat "* Note\nSee [@workE].\n\n#+LANGUAGE: fr\n")))
        (buf nil))
    (with-temp-buffer
      (insert-file-contents org)
      (goto-char (point-min))
      (insert "#+LANGUAGE: en\n")
      (write-region (point-min) (point-max) org nil 'silent))
    (unwind-protect
        (progn
          (setq buf (find-file-noselect org))
          (with-current-buffer buf
            (org-hugo-export-all-wim-to-md)))
      (when (buffer-live-p buf)
        (kill-buffer buf)))
    (rg-cite-roundc-assert-pandoc-lang
     (expand-file-name "content/posts/lang-after.md"
                       (expand-file-name "out" rg-cite-roundc-dir))
     " et ")))

(ert-deftest rg-pandoc-route-keeps-each-post-language ()
  "Each Pandoc post uses the language Org exports for that post.
A source block in the first post stays text. EXPORT_LANGUAGE on
that post wins, and the next post keeps the file language."
  (rg-cite-roundc-prepare)
  (rg-cite-roundc-extra-bib)
  (let ((org (rg-cite-roundc-write
              "lang-posts" 'pandoc nil
              (concat "* French\n"
                      ":PROPERTIES:\n"
                      ":EXPORT_FILE_NAME: lang-sub-fr\n"
                      ":EXPORT_LANGUAGE: fr\n"
                      ":END:\n"
                      "#+begin_src org\n"
                      "#+language: en\n"
                      "#+end_src\n\n"
                      "See [@workE].\n"
                      "* German\n"
                      ":PROPERTIES:\n"
                      ":EXPORT_FILE_NAME: lang-sub-de\n"
                      ":END:\n"
                      "See [@workE].\n")))
        (buf nil))
    (with-temp-buffer
      (insert-file-contents org)
      (goto-char (point-min))
      (insert "#+LANGUAGE: de\n")
      (write-region (point-min) (point-max) org nil 'silent))
    (unwind-protect
        (progn
          (setq buf (find-file-noselect org))
          (with-current-buffer buf
            (org-hugo-export-all-wim-to-md)))
      (when (buffer-live-p buf)
        (kill-buffer buf))))
  (rg-cite-roundc-assert-pandoc-lang
   (expand-file-name "content/posts/lang-sub-fr.md"
                     (expand-file-name "out" rg-cite-roundc-dir))
   " et "
   "#+language: en")
  (rg-cite-roundc-assert-pandoc-lang
   (expand-file-name "content/posts/lang-sub-de.md"
                     (expand-file-name "out" rg-cite-roundc-dir))
   " und "))

(provide 'cite-match)
;;; cite-match.el ends here
