;; http-child.ss -- helper for test-http-local.ss.
;; GETs the URL given as its argument in a fresh process, so a test can set
;; environment variables that libcurl reads once per process. Prints the
;; raised error message, or OK <status>.
(import (chezscheme) (scheme-agent http))
(display
 (guard (exn (#t (if (message-condition? exn) (condition-message exn) "?")))
   (string-append "OK " (number->string (car (http-get (cadr (command-line)) '()))))))
(newline)
