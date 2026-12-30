;; procedures.ss
;; Splits a Scheme program into its top-level procedures and keeps each in
;; the graph memory, and puts stored ones in front of a program that calls
;; them.
;;
;; A program here is one the checker accepted. In such a program only
;; (define name value) and (define (name . args) body ...) at the top level
;; bind a name, and no name is defined twice.
;;
;; The code kept for a procedure is every definition it needs, as written
;; and in program order, its own among them. Needs are found by name: every
;; symbol outside a quote that the program defines. A local variable of such
;; a name brings a definition that is not needed, which does no harm.
;;
;; A procedure is left out when the program may have changed a value it needs
;; before it was called: loaded alone, it would find that value as first
;; defined. One that is nested in another is no top-level procedure.
;;
;; In front of a program, whatever a stored procedure brings along is renamed
;; to procedure:name. The program, or another stored procedure, may have a
;; different helper of the same name, or mean the built-in of that name.
;; A constant that two of them bring is there once, so it is one object to
;; both. Data that changes, or that is made with another definition, is there
;; once for each, and two that were written to share some must not be loaded
;; together: sharing-procedures finds them.

(library (scheme-agent procedures)
  (export program-procedures
          found-procedure-name
          found-procedure-header
          found-procedure-comment
          found-procedure-code
          found-procedure-calls
          store-program-procedures!
          with-procedures
          sharing-procedures
          procedures-to-load
          recalled-procedures
          procedure-description-limit)
  (import (chezscheme)
          (scheme-agent fts)
          (scheme-agent graph-store)
          (scheme-agent util))

  ;; The most characters of a description. Three fit in 1,500.
  (define procedure-description-limit 500)
  ;; The most characters of each part, so that no part pushes out the next.
  (define part-limit 110)
  ;; How many of a program's calls are tried for the example.
  (define example-tries 5)

  ;; calls are the program's expressions (name arg ...) that use no other
  ;; name it defines, outermost first.
  (define-record-type found-procedure (fields name header comment code calls))

  ;; One top-level form: its datum, its text and the comment that touches it
  ;; from above. name is the symbol it defines, or #f.
  (define-record-type form (fields datum text comment name))

  ;; -------------------------------------------------------------------------
  ;; Reading a program
  ;; -------------------------------------------------------------------------

  (define (program-forms code)
    (let ((port (open-input-string code)))
      (let loop ((from 0) (acc '()))
        (let ((datum (read port)))
          (if (eof-object? datum)
              (reverse acc)
              (let-values (((start comment) (skip-comments code from))
                           ((end) (port-position port)))
                (loop end (cons (make-form datum (substring code start end) comment (defined-name datum))
                                acc))))))))

  ;; Where the first line of code after from starts, and the text of the
  ;; comment lines that end right above it. What is left of the line at from
  ;; belongs to the form before.
  (define (skip-comments code from)
    (let loop ((pos from) (own-line? (= from 0)) (comment '()))
      (let ((start (skip-spaces code pos)))
        (if (char=? (string-ref code start) #\;)
            (let ((end (line-end code start)))
              (loop (next-line code end) #t
                    (cond ((not (or own-line? (> (line-ends code pos start) 0))) '())
                          ;; A blank line parts it from the comment before.
                          ((> (line-ends code pos start) 0) (list (comment-text code start end)))
                          (else (cons (comment-text code start end) comment)))))
            (values start
                    (if (= 0 (line-ends code pos start)) (string-join (reverse comment) " ") ""))))))

  ;; There is a form after pos, so neither runs off the end.
  (define (skip-spaces code pos)
    (if (char-whitespace? (string-ref code pos)) (skip-spaces code (+ pos 1)) pos))
  (define (line-end code pos)
    (if (line-end? (string-ref code pos)) pos (line-end code (+ pos 1))))
  ;; Past the line end at pos; a return and the newline after it are one.
  (define (next-line code pos)
    (+ pos (if (and (char=? (string-ref code pos) #\return) (char=? (string-ref code (+ pos 1)) #\newline)) 2 1)))

  ;; The characters that end a comment for read.
  (define (line-end? c) (memv c '(#\newline #\return #\x85 #\x2028)))

  (define (line-ends code from to)
    (length (filter line-end? (string->list (substring code from to)))))

  (define (comment-text code start end)
    (one-line (substring code (let skip ((i start)) (if (and (< i end) (char=? (string-ref code i) #\;)) (skip (+ i 1)) i))
                         end)))

  ;; The words of s with one space between them.
  (define (one-line s)
    (let loop ((cs (string->list s)) (acc '()))
      (cond ((null? cs)
             (list->string (reverse (if (and (pair? acc) (char=? (car acc) #\space)) (cdr acc) acc))))
            ((not (char-whitespace? (car cs))) (loop (cdr cs) (cons (car cs) acc)))
            ((or (null? acc) (char=? (car acc) #\space)) (loop (cdr cs) acc))
            (else (loop (cdr cs) (cons #\space acc))))))

  ;; -------------------------------------------------------------------------
  ;; Definitions and what they need
  ;; -------------------------------------------------------------------------

  (define (defined-name d)
    (and (pair? d) (eq? (car d) 'define) (pair? (cdr d))
         (if (pair? (cadr d)) (caadr d) (cadr d))))

  ;; The ways to call what a definition makes, as (name . args), or '() when
  ;; it makes no procedure that shows them.
  (define (headers d)
    (if (pair? (cadr d))
        (list (cadr d))
        (let ((value (and (pair? (cddr d)) (caddr d))))
          (cond ((not (pair? value)) '())
                ((eq? (car value) 'lambda) (list (cons (cadr d) (cadr value))))
                ((eq? (car value) 'case-lambda)
                 (map (lambda (clause) (cons (cadr d) (car clause))) (cdr value)))
                (else '())))))

  ;; Calls visit on every pair in d outside a quote.
  (define (walk visit d)
    (when (and (pair? d) (not (eq? (car d) 'quote)))
      (visit d)
      (let loop ((d d))
        (when (pair? d)
          (walk visit (car d))
          (loop (cdr d))))))

  ;; The symbols in d outside a quote.
  (define (symbols d)
    (let ((h (make-eq-hashtable)))
      (define (note! x) (when (symbol? x) (hashtable-set! h x #t)))
      (note! d)
      (walk (lambda (p)
              (let loop ((p p))
                (if (pair? p) (begin (note! (car p)) (loop (cdr p))) (note! p))))
            d)
      (vector->list (hashtable-keys h))))

  ;; The forms that form needs, itself first.
  (define (closure form forms)
    (let loop ((todo (list form)) (found '()))
      (cond ((null? todo) (reverse found))
            ((memq (car todo) found) (loop (cdr todo) found))
            (else
             (let ((used (symbols (form-datum (car todo)))))
               (loop (append (cdr todo)
                             (filter (lambda (f) (and (form-name f) (memq (form-name f) used))) forms))
                     (cons (car todo) found)))))))

  (define (procedure-form? f) (and (form-name f) (pair? (headers (form-datum f)))))

  ;; Whether a form in forms uses one of names.
  (define (uses? forms names)
    (exists (lambda (f) (exists (lambda (s) (memq s names)) (symbols (form-datum f)))) forms))

  ;; The names a form sets.
  (define (names-set f)
    (let ((names '()))
      (walk (lambda (p)
              (when (and (eq? (car p) 'set!) (pair? (cdr p)))
                (set! names (cons (cadr p) names))))
            (form-datum f))
      names))

  ;; The built-ins that change data, set! among them.
  (define changers '(set! vector-set! vector-fill!))

  (define (holds-vector? d)
    (or (vector? d) (and (pair? d) (or (holds-vector? (car d)) (holds-vector? (cdr d))))))

  ;; Whether f is a value that can change while its name stays bound to it:
  ;; one made with a vector, or with a variable it sets itself. No other
  ;; data the checker lets a program make can change.
  (define (changeable? f forms)
    (and (not (procedure-form? f))
         (let ((made-of (closure f forms)))
           (or (uses? made-of '(make-vector vector list->vector set!))
               (exists (lambda (m) (holds-vector? (form-datum m))) made-of)))))

  ;; Whether the program may change what form needs before it calls form.
  ;; Only its values and expressions run by themselves. One of them that is
  ;; not part of needed counts when what it runs both reaches the value and
  ;; changes some data; which data is not worked out. What form itself changes
  ;; does not count: a table it fills as it goes is its own business.
  (define (set-from-outside? form needed forms)
    (exists (lambda (f)
              (and (not (memq f needed))
                   (not (procedure-form? f))
                   (let* ((reached (closure f forms))
                          (run (closure f (remq form forms)))
                          (set (apply append (map names-set run)))
                          (changes? (uses? run changers)))
                     (exists (lambda (n)
                               (or (memq (form-name n) set)
                                   (and changes? (memq n reached) (changeable? n forms))))
                             needed))))
            forms))

  ;; -------------------------------------------------------------------------
  ;; A program's procedures
  ;; -------------------------------------------------------------------------

  ;; The calls of name in forms that no procedure holds.
  (define (calls name forms)
    (let ((others (remq name (filter values (map form-name forms)))) (found '()))
      (for-each
       (lambda (f)
         (unless (procedure-form? f)
           (walk (lambda (p)
                   (when (and (eq? (car p) name) (list? p)
                              (not (exists (lambda (s) (memq s others)) (symbols p))))
                     (set! found (cons p found))))
                 (form-datum f))))
       forms)
      (reverse found)))

  ;; A datum on one line, a quote as '. Only pretty-print writes it so.
  (define (written datum)
    (string-trim-right-newline
     (call-with-string-output-port
      (lambda (p)
        (parameterize ((pretty-line-length (greatest-fixnum))
                       (pretty-one-line-limit (greatest-fixnum))
                       (print-brackets #f))
          (pretty-print datum p))))))

  (define (program-procedures code)
    (let ((forms (program-forms code)))
      (let loop ((todo forms) (acc '()))
        (if (null? todo)
            (reverse acc)
            (let* ((form (car todo))
                   (ways (if (form-name form) (headers (form-datum form)) '()))
                   (needed (if (null? ways) '() (closure form forms))))
              (loop (cdr todo)
                    (if (or (null? ways) (set-from-outside? form needed forms))
                        acc
                        (cons (make-found-procedure
                               (symbol->string (form-name form))
                               (string-join (map written ways) " or ")
                               (form-comment form)
                               (string-join (map form-text (filter (lambda (f) (memq f needed)) forms)) "\n")
                               (calls (form-name form) forms))
                              acc))))))))

  ;; -------------------------------------------------------------------------
  ;; Storing them
  ;; -------------------------------------------------------------------------

  (define (cut s n) (if (> (string-length s) n) (substring s 0 n) s))

  ;; The first sentence of text, on one line. It ends at a . ? or ! before a
  ;; space, or at a blank line.
  (define (first-sentence text)
    (let loop ((cs (string->list text)) (acc '()) (ended? #f) (line-blank? #f))
      (define (done) (one-line (list->string (reverse acc))))
      (cond ((null? cs) (done))
            ((not (char-whitespace? (car cs)))
             (loop (cdr cs) (cons (car cs) acc) (and (memv (car cs) '(#\. #\? #\!)) #t) #f))
            ((or ended? (and line-blank? (char=? (car cs) #\newline) (not (string=? (done) "")))) (done))
            (else (loop (cdr cs) (cons (car cs) acc) #f (or line-blank? (char=? (car cs) #\newline)))))))

  ;; One call of p and its value, or "" when none of those tried has a value
  ;; or fits.
  (define (example p evaluate)
    (or (exists (lambda (call)
                  (let* ((text (written call))
                         (value (and (< (string-length text) part-limit)
                                     (evaluate (string-append (found-procedure-code p) "\n" text))))
                         (line (and value (string-append text " => " value))))
                    (and line (<= (string-length line) part-limit) line)))
                (take-at-most (found-procedure-calls p) example-tries))
        ""))

  (define (description p task evaluate)
    (string-join
     (cons (cut (found-procedure-header p) part-limit)
           (filter values
                   (map (lambda (label text) (and (not (string=? text "")) (string-append label (cut text part-limit))))
                        '("" "Written for: " "Example: ")
                        (list (found-procedure-comment p) (first-sentence task) (example p evaluate)))))
     "\n"))

  ;; Keeps the procedures of a program that the checker accepted. task is what
  ;; the program was written for, graded? whether a grader found it right.
  ;; evaluate takes code and returns its value in text, or #f. loaded are the
  ;; stored procedures that ran in front of the program, as with-procedures
  ;; takes them: those kept hold what they need of them, and they are not kept
  ;; again. Returns the ids of those kept, in program order; one that a note
  ;; corrects is not.
  (define store-program-procedures!
    (case-lambda
      ((g code task graded? evaluate)
       (store-program-procedures! g code task graded? evaluate '()))
      ((g code task graded? evaluate loaded)
       (let* ((own (map defined-name (read-all-data code)))
              (own? (lambda (p) (memq (string->symbol (found-procedure-name p)) own))))
         (let loop ((ps (filter own? (program-procedures (with-procedures loaded code)))) (ids '()))
           (if (null? ps)
               (reverse ids)
               (let* ((p (car ps))
                      (id (graph-store-add-procedure! g (found-procedure-name p) (found-procedure-code p)
                                                      (description p task evaluate) graded?)))
                 (loop (cdr ps) (if id (cons id ids) ids)))))))))

  ;; -------------------------------------------------------------------------
  ;; Loading them
  ;; -------------------------------------------------------------------------

  ;; The stored procedures a program may call, as an alist from name to code.
  (define recalled-procedures (make-parameter '()))

  ;; The text of a program with the stored procedures loaded, an alist from
  ;; name to code, in front of it. The checker must read this whole text: a
  ;; procedure it accepted alone can be part of an endless loop.
  ;; Each definition is on a line of its own. All that a procedure brings but
  ;; itself is renamed. A constant that one before it brought is not repeated.
  ;; constants is an alist from such a datum to its new name.
  (define (with-procedures loaded code)
    (let load ((todo loaded) (constants '()) (lines '()))
      (if (null? todo)
          (string-append (apply string-append (reverse lines)) code)
          (let* ((name (caar todo))
                 (forms (program-forms (cdar todo)))
                 (there (lambda (f) (and (constant? f forms) (assoc (as-first-named f) constants))))
                 (names (map (lambda (f)
                               (cons (form-name f)
                                     (cond ((there f) => cdr)
                                           ((eq? (form-name f) (string->symbol name)) (form-name f))
                                           (else (string->symbol (format "~a:~a" name (form-name f)))))))
                             forms))
                 (new-name (lambda (s) (cond ((assq s names) => cdr) (else s))))
                 (own (remp there forms)))
            (load (cdr todo)
                  (append (map (lambda (f) (cons (as-first-named f) (new-name (form-name f))))
                               (filter (lambda (f) (constant? f forms)) own))
                          constants)
                  (append (reverse (map (lambda (f) (string-append (written (rename-symbols new-name (form-datum f))) "\n")) own))
                          lines))))))

  (define (data-form? f) (and (form-name f) (not (procedure-form? f))))

  ;; Whether f is data made with no other definition in forms. Two such of the
  ;; same text have the same value.
  (define (constant? f forms) (and (data-form? f) (equal? (closure f forms) (list f))))

  ;; The names of the first two of loaded that bring the same data, which
  ;; with-procedures cannot make one object to both, or #f: data that the
  ;; program or any of loaded may change, that is no constant, or that one of
  ;; them has twice. Whether they were written to share it is not known: two
  ;; counters can look the same.
  (define (sharing-procedures loaded code)
    (let* ((parts (map (lambda (l) (program-forms (cdr l))) loaded))
           (changes? (uses? (apply append (program-forms code) parts) changers)))
      (define (same v forms)
        (filter (lambda (w) (equal? (as-first-named v) (as-first-named w))) forms))
      (define (same-data? a b)
        (exists (lambda (v)
                  (and (data-form? v)
                       (pair? (same v b))
                       (or (memq (form-name v) (apply append (map names-set a)))
                           (and changes? (changeable? v a))
                           (not (constant? v a))
                           (pair? (cdr (same v a))))))
                a))
      (let loop ((names (map car loaded)) (parts parts))
        (and (pair? names)
             (let ((other (find (lambda (o) (or (same-data? (car parts) (cdr o)) (same-data? (cdr o) (car parts))))
                                (map cons (cdr names) (cdr parts)))))
               (if other (list (car names) (car other)) (loop (cdr names) (cdr parts))))))))

  (define (as-first-named form) (rename-symbols first-name (form-datum form)))

  ;; d with new-name applied to every symbol that is no data. A local
  ;; variable of a helper's name is renamed wherever it stands, which changes
  ;; nothing.
  (define (rename-symbols new-name d)
    (let walk ((d d))
      (cond ((symbol? d) (new-name d))
            ((not (pair? d)) d)
            ((eq? (car d) 'quote) d)
            ;; Each clause of a case starts with data.
            ((eq? (car d) 'case)
             (cons* 'case (walk (cadr d))
                    (map (lambda (clause) (cons (car clause) (walk (cdr clause)))) (cddr d))))
            (else (cons (walk (car d)) (walk (cdr d)))))))

  ;; What with-procedures takes for the stored procedures ids. One that a note
  ;; corrects is left out, and so is one that holds all the code of such a
  ;; one: it was stored with it, and is as wrong.
  (define (procedures-to-load g ids)
    (define (code-of id) (graph-node-body (graph-store-get g id)))
    (define (definitions id) (map as-first-named (program-forms (code-of id))))
    (let ((corrected (map definitions (graph-store-corrected-procedures g))))
      (define (wrong? id)
        (let ((mine (definitions id)))
          (exists (lambda (c) (for-all (lambda (d) (member d mine)) c)) corrected)))
      (map (lambda (id) (cons (graph-store-procedure-name g id) (code-of id)))
           (remp wrong? ids))))

  ;; What a symbol was called before with-procedures renamed it, any number of
  ;; times.
  (define (first-name s)
    (let loop ((cs (reverse (string->list (symbol->string s)))) (acc '()))
      (if (or (null? cs) (and (char=? (car cs) #\:) (pair? acc)))
          (string->symbol (list->string acc))
          (loop (cdr cs) (cons (car cs) acc)))))

  )
