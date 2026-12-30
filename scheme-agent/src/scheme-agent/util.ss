;; util.ss
;; String and port utilities for scheme-agent.

(library (scheme-agent util)
  (export read-all-string
          read-all-data
          string-join
          string-trim-right-newline
          shell-quote
          json-ref)
  (import (rnrs))

  ;; Read all available characters from a textual input port into a string.
  (define (read-all-string port)
    (let loop ((chars '()))
      (let ((c (read-char port)))
        (if (eof-object? c)
            (list->string (reverse chars))
            (loop (cons c chars))))))

  ;; The data written in a string, in order.
  (define (read-all-data text)
    (let ((port (open-string-input-port text)))
      (let loop ((acc '()))
        (let ((d (read port)))
          (if (eof-object? d) (reverse acc) (loop (cons d acc)))))))

  ;; Join a list of strings with a separator.
  (define (string-join strs sep)
    (if (null? strs)
        ""
        (let loop ((rest (cdr strs))
                   (acc (car strs)))
          (if (null? rest)
              acc
              (loop (cdr rest)
                    (string-append acc sep (car rest)))))))

  ;; Remove trailing newline characters from a string.
  (define (string-trim-right-newline s)
    (let loop ((end (string-length s)))
      (if (and (> end 0)
               (let ((c (string-ref s (- end 1))))
                 (or (char=? c #\newline)
                     (char=? c #\return))))
          (loop (- end 1))
          (substring s 0 end))))

  ;; Shell-escape a string by wrapping in single quotes.
  (define (shell-quote s)
    (string-append "'"
                   (let ((len (string-length s)))
                     (let loop ((i 0) (acc '()))
                       (if (= i len)
                           (list->string (reverse acc))
                           (let ((c (string-ref s i)))
                             (if (char=? c #\')
                                 (loop (+ i 1)
                                       (append (reverse (string->list "'\\''")) acc))
                                 (loop (+ i 1) (cons c acc)))))))
                   "'"))

  ;; ---------------------------------------------------------------------------
  ;; JSON object accessor
  ;; ---------------------------------------------------------------------------

  ;; Look up a key in a JSON object (vector of (key . value) pairs).
  ;; Keys from json-read are strings; we also accept symbols for convenience.
  (define (json-ref obj key . default)
    (let ((len (vector-length obj))
          (key-str (if (symbol? key) (symbol->string key) key)))
      (let loop ((i 0))
        (cond
          ((= i len)
           (if (null? default)
               (error 'json-ref "key not found" key)
               (car default)))
          (else
           (let* ((entry (vector-ref obj i))
                  (k (car entry)))
             (if (or (and (string? k) (string=? k key-str))
                     (and (symbol? k) (string=? (symbol->string k) key-str)))
                 (cdr entry)
                 (loop (+ i 1)))))))))

  )
