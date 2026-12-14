;; bridge.ss -- the Chez end of paper_eval/tool_bridge.py (card HC-72).
;;
;;   scheme --libdirs <scheme-agent/src>:<packrat>:<packrat>/examples \
;;          --program bridge.ss <code-file> <tools-file>
;;
;; tools-file is a JSON array of {"name": ..., "params": [...]}. Each tool
;; becomes a procedure in scheme-agent's sandbox environment taking its
;; params positionally. A call writes one line {"tool": name, "args": {...}}
;; to stdout and blocks on one stdin line, {"result": v} or {"error": msg};
;; an error raises in the program. The program's own output is captured, so
;; stdout carries only protocol lines. The last line is
;; {"done": true, "value": ..., "output": ...} or {"done": false, ...}.

(import (chezscheme)
        (chaos json)
        (scheme-agent tools scheme-eval))

(define protocol-out (current-output-port))

;; json-write streams as it walks, so a value it cannot encode would leave
;; half a line on the protocol. Encode whole first; a raise sends nothing.
(define (send obj)
  (put-string protocol-out
              (call-with-string-output-port (lambda (p) (json-write obj p))))
  (newline protocol-out)
  (flush-output-port protocol-out))

;; JSON has no exact fractions, so (/ 1 2) goes as 0.5.
(define (jsonable x)
  (cond ((and (number? x) (exact? x) (not (integer? x))) (inexact x))
        ((pair? x) (cons (jsonable (car x)) (jsonable (cdr x))))
        ((vector? x) (vector-map jsonable x))
        (else x)))

(define (read-reply)
  (let ((line (get-line (current-input-port))))
    (when (eof-object? line)
      (error 'bridge "driver closed the protocol"))
    (json-read (open-string-input-port line))))

(define (reply-ref reply key)
  (let loop ((i 0))
    (cond ((= i (vector-length reply)) #f)
          ((string=? (car (vector-ref reply i)) key) (vector-ref reply i))
          (else (loop (+ i 1))))))

(define (make-tool name params)
  (lambda args
    (unless (= (length args) (length params))
      (error (string->symbol name)
             (format "expected ~a argument(s), got ~a" (length params) (length args))))
    (send (vector (cons "tool" name)
                  (cons "args" (list->vector (map cons params (map jsonable args))))))
    (let* ((reply (read-reply))
           (err (reply-ref reply "error")))
      (if err
          (error (string->symbol name) (cdr err))
          (cdr (reply-ref reply "result"))))))

(define (spec-ref spec key)
  (cdr (reply-ref spec key)))

(define (load-tools path)
  (map (lambda (spec)
         (let ((name (spec-ref spec "name")))
           (cons (string->symbol name) (make-tool name (spec-ref spec "params")))))
       (call-with-input-file path json-read)))

(define (eval-all code env)
  (let ((port (open-string-input-port code)))
    (let loop ((result (void)))
      (let ((expr (read port)))
        (if (eof-object? expr)
            result
            (loop (eval expr env)))))))

(define (show v)
  (if (string? v) v (call-with-string-output-port (lambda (p) (display v p)))))

(define (main code-path tools-path)
  (let ((env (make-sandbox-env (load-tools tools-path)))
        (code (call-with-input-file code-path get-string-all))
        (captured (open-output-string)))
    (guard (exn
            (#t (send (vector (cons "done" #f)
                              (cons "error" (call-with-string-output-port
                                              (lambda (p) (display-condition exn p))))
                              (cons "output" (get-output-string captured))))))
      (let ((value (parameterize ((current-output-port captured))
                     (eval-all code env))))
        (send (vector (cons "done" #t)
                      (cons "value" (show value))
                      (cons "output" (get-output-string captured))))))))

(let ((args (cdr (command-line))))
  (main (car args) (cadr args)))
