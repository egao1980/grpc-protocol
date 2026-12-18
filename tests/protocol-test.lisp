(in-package #:grpc-protocol/tests)

(defclass mock-backend (grpc-protocol:grpc-backend) ())

(defclass mock-channel (grpc-protocol:grpc-channel)
  ((last-metadata :initform nil :accessor mock-last-metadata)))

(defclass mock-stream (grpc-protocol:grpc-stream)
  ((inbox :initarg :inbox :initform nil :accessor mock-inbox)
   (outbox :initform nil :accessor mock-outbox)))

(defmethod grpc-protocol:backend-grpc-connect ((backend mock-backend) target
                                               &key credentials metadata)
  (make-instance 'mock-channel
                 :target target
                 :backend backend
                 :credentials credentials
                 :metadata metadata))

(defmethod grpc-protocol:backend-grpc-call ((channel mock-channel) method request
                                            &key timeout metadata)
  (declare (ignore timeout))
  (setf (mock-last-metadata channel) metadata)
  (list :ok method request
        (grpc-protocol:grpc-channel-target channel)
        (getf metadata :response-class)))

(defmethod grpc-protocol:backend-grpc-stream ((channel mock-channel) method
                                              &key metadata)
  (make-instance 'mock-stream
                 :channel channel
                 :method method
                 :inbox (copy-list (getf metadata :inbox))))

(defmethod grpc-protocol:grpc-send ((stream mock-stream) message &key)
  (push message (mock-outbox stream))
  message)

(defmethod grpc-protocol:grpc-recv ((stream mock-stream) &key timeout)
  (declare (ignore timeout))
  (let ((next (pop (mock-inbox stream))))
    (or next :eof)))

(defun with-mock (fn)
  (let ((grpc-protocol:*grpc-backend* (make-instance 'mock-backend)))
    (funcall fn)))

(deftest call-class-exists
  (ok (find-class 'grpc-protocol:grpc-call)))

(deftest bare-channel-unimplemented
  (let ((ch (make-instance 'grpc-protocol:grpc-channel :target "localhost:1")))
    (ok (signals (grpc-protocol:grpc-call ch "/pkg.Svc/Ping" #())
                 'grpc-protocol:grpc-error))))

(deftest no-backend-signals
  (let ((grpc-protocol:*grpc-backend* nil))
    (ok (signals (grpc-protocol:grpc-connect "localhost:50051")
                 'grpc-protocol:grpc-error))))

(deftest base-backend-unimplemented
  (let ((grpc-protocol:*grpc-backend* (make-instance 'grpc-protocol:grpc-backend)))
    (ok (signals (grpc-protocol:grpc-connect "localhost:50051")
                 'grpc-protocol:grpc-error))))

(deftest connect-call-roundtrip
  (with-mock
    (lambda ()
      (let ((ch (grpc-protocol:grpc-connect "localhost:1"
                                            :credentials :insecure
                                            :metadata '(:a 1))))
        (ok (typep ch 'grpc-protocol:grpc-channel))
        (ok (equal "localhost:1" (grpc-protocol:grpc-channel-target ch)))
        (ok (eq :insecure (grpc-protocol:grpc-channel-credentials ch)))
        (let ((result (grpc-protocol:grpc-call ch "/pkg.Svc/Ping" #(1 2)
                                               :metadata '(:response-class foo))))
          (ok (equalp (list :ok "/pkg.Svc/Ping" #(1 2) "localhost:1" 'foo)
                      result)))
        (grpc-protocol:grpc-close ch)
        (ok (grpc-protocol:grpc-channel-closed-p ch))
        (ok (signals (grpc-protocol:grpc-call ch "/pkg.Svc/Ping" #())
                     'grpc-protocol:grpc-error))))))

(deftest stream-send-recv
  (with-mock
    (lambda ()
      (let* ((ch (grpc-protocol:grpc-connect "localhost:1"))
             (st (grpc-protocol:grpc-stream ch "/pkg.Svc/Chat"
                                            :metadata '(:inbox (a b)))))
        (ok (typep st 'grpc-protocol:grpc-stream))
        (ok (eq ch (grpc-protocol:grpc-stream-channel st)))
        (ok (equal "/pkg.Svc/Chat" (grpc-protocol:grpc-stream-method st)))
        (ok (eq 'a (grpc-protocol:grpc-recv st)))
        (ok (eq 'b (grpc-protocol:grpc-recv st)))
        (ok (eq :eof (grpc-protocol:grpc-recv st)))
        (ok (eq 'x (grpc-protocol:grpc-send st 'x)))
        (ok (equal '(x) (mock-outbox st)))
        (grpc-protocol:grpc-close st)
        (ok (grpc-protocol:grpc-stream-closed-p st))))))

(deftest default-stream-ops-unimplemented
  (let ((st (make-instance 'grpc-protocol:grpc-stream
                           :channel nil :method "/x")))
    (ok (signals (grpc-protocol:grpc-send st 1) 'grpc-protocol:grpc-error))
    (ok (signals (grpc-protocol:grpc-recv st) 'grpc-protocol:grpc-error))))

(deftest connect-stores-compression
  (with-mock
    (lambda ()
      (let ((ch (grpc-protocol:grpc-connect "localhost:1" :compression :gzip)))
        (ok (eq :gzip (grpc-protocol:grpc-channel-compression ch)))
        (ok (eq :gzip (getf (grpc-protocol:grpc-channel-metadata ch) :compression)))))))

(deftest call-overrides-compression
  (with-mock
    (lambda ()
      (let ((ch (grpc-protocol:grpc-connect "localhost:1" :compression :gzip)))
        (grpc-protocol:grpc-call ch "/pkg.Svc/Ping" #() :compression :deflate)
        (ok (eq :deflate (getf (mock-last-metadata ch) :compression)))
        (ok (eq :gzip (grpc-protocol:grpc-channel-compression ch)))))))

(deftest error-slots
  (let ((c (make-condition 'grpc-protocol:grpc-error
                           :status :unavailable
                           :message "down"
                           :details '(:retry 1))))
    (ok (eq :unavailable (grpc-protocol:grpc-error-status c)))
    (ok (equal "down" (grpc-protocol:grpc-error-message c)))
    (ok (equal '(:retry 1) (grpc-protocol:grpc-error-details c)))))

(deftest method-handler-normalizes
  (let ((h (grpc-protocol:make-grpc-method-handler
            "pkg.Svc/Ping" #'identity :kind :unary)))
    (ok (equal "/pkg.Svc/Ping" (grpc-protocol:grpc-method-handler-method h)))
    (ok (eq :unary (grpc-protocol:grpc-method-handler-kind h)))
    (ok (eq #'identity (grpc-protocol:grpc-method-handler-function h)))))

(deftest method-handler-rejects-kind
  (ok (signals (grpc-protocol:make-grpc-method-handler
                "/x" #'identity :kind :nope)
               'grpc-protocol:grpc-error)))

(deftest find-handler-from-list
  (let* ((h (grpc-protocol:make-grpc-method-handler
             "/pkg.Svc/Ping" #'identity))
         (found (grpc-protocol:find-grpc-method-handler (list h) "pkg.Svc/Ping")))
    (ok (eq h found))
    (ok (null (grpc-protocol:find-grpc-method-handler (list h) "/nope")))))

(deftest find-handler-from-function
  (let ((found (grpc-protocol:find-grpc-method-handler
                (lambda (method)
                  (when (equal method "/pkg.Svc/Ping")
                    #'identity))
                "/pkg.Svc/Ping")))
    (ok (typep found 'grpc-protocol:grpc-method-handler))
    (ok (eq :unary (grpc-protocol:grpc-method-handler-kind found)))))

(deftest base-backend-serve-unimplemented
  (let ((grpc-protocol:*grpc-backend* (make-instance 'grpc-protocol:grpc-backend)))
    (ok (signals (grpc-protocol:grpc-serve '())
                 'grpc-protocol:grpc-error))))

(deftest serve-requires-backend
  (let ((grpc-protocol:*grpc-backend* nil))
    (ok (signals (grpc-protocol:grpc-serve '())
                 'grpc-protocol:grpc-error))))

(defclass mock-server (grpc-protocol:grpc-server) ())

(defmethod grpc-protocol:backend-grpc-serve ((backend mock-backend) handlers
                                             &key host port credentials metadata)
  (declare (ignore metadata))
  (let ((s (make-instance 'mock-server
                          :backend backend
                          :host (or host "127.0.0.1")
                          :port (or port 0)
                          :credentials credentials
                          :handlers handlers)))
    (setf (grpc-protocol:grpc-server-running-p s) t)
    s))

(deftest mock-serve-stop
  (with-mock
    (lambda ()
      (let* ((h (grpc-protocol:make-grpc-method-handler
                 "/pkg.Svc/Ping" #'identity :kind :bidi))
             (s (grpc-protocol:grpc-serve (list h)
                                          :host "127.0.0.1"
                                          :port 8443
                                          :credentials '(:ssl :cert "c" :key "k"))))
        (ok (typep s 'grpc-protocol:grpc-server))
        (ok (grpc-protocol:grpc-server-running-p s))
        (ok (equal "127.0.0.1" (grpc-protocol:grpc-server-host s)))
        (ok (eql 8443 (grpc-protocol:grpc-server-port s)))
        (ok (eq h (grpc-protocol:find-grpc-method-handler
                   (grpc-protocol:grpc-server-handlers s)
                   "/pkg.Svc/Ping")))
        (grpc-protocol:grpc-stop s)
        (ok (not (grpc-protocol:grpc-server-running-p s)))))))

;;; grpc-protocol#9: server handlers read the incoming call's metadata.

(defun %octets (&rest bytes)
  (coerce bytes '(vector (unsigned-byte 8))))

(deftest parse-grpc-metadata-shape
  (let ((md (grpc-protocol:parse-grpc-metadata
             '((":path" . "/pkg.Svc/Ping")
               ("content-type" . "application/grpc")
               ("te" . "trailers")
               ("content-length" . "8")
               ("grpc-timeout" . "5S")
               ("grpc-accept-encoding" . "gzip")
               ("Authorization" . "Bearer a")
               ("x-k" . "1")
               (:x-k . "2")
               ("user-agent" . "ua")
               ("trace-bin" . "AQID")
               ("trace-bin" . "AQIDBA==")))))
    (ok (equalp `(("authorization" . "Bearer a")
                  ("x-k" . "1")
                  ("x-k" . "2")
                  ("user-agent" . "ua")
                  ("trace-bin" . ,(%octets 1 2 3))
                  ("trace-bin" . ,(%octets 1 2 3 4)))
                md)
        "reserved headers left out, names lower-cased, repeats kept, -bin decoded")
    (ok (typep (cdr (assoc "trace-bin" md :test #'string=))
               '(vector (unsigned-byte 8))))
    (ok (stringp (cdr (assoc "x-k" md :test #'string=)))))
  (ok (null (grpc-protocol:parse-grpc-metadata nil)))
  (ok (signals (grpc-protocol:parse-grpc-metadata '(("x-bin" . "not base64!")))
               'grpc-protocol:grpc-error)))

(deftest grpc-metadata-readers
  (let ((md `(("authorization" . "Bearer a")
              ("x-k" . "1")
              ("x-k" . "2")
              ("trace-bin" . ,(%octets 7)))))
    (ok (equal "Bearer a" (grpc-protocol:grpc-metadata-value md "authorization")))
    (ok (equal "Bearer a" (grpc-protocol:grpc-metadata-value md :authorization))
        "a symbol names the key")
    (ok (equal "Bearer a" (grpc-protocol:grpc-metadata-value md "Authorization"))
        "case-insensitive")
    (ok (equal "1" (grpc-protocol:grpc-metadata-value md "x-k")) "first value")
    (ok (equal '("1" "2") (grpc-protocol:grpc-metadata-values md "x-k")))
    (ok (equalp (list (%octets 7)) (grpc-protocol:grpc-metadata-values md "trace-bin")))
    (ok (equal '(nil nil)
               (multiple-value-list (grpc-protocol:grpc-metadata-value md "missing"))))
    (ok (equal '("Bearer a" t)
               (multiple-value-list
                (grpc-protocol:grpc-metadata-value md "authorization"))))
    (ok (null (grpc-protocol:grpc-metadata-values md "missing")))))

(deftest accept-stream-carries-metadata
  (let ((s (make-instance 'grpc-protocol:grpc-accept-stream
                          :channel nil
                          :method "/pkg.Svc/Ping"
                          :metadata '(("authorization" . "Bearer a")))))
    (ok (typep s 'grpc-protocol:grpc-stream))
    (ok (equal "/pkg.Svc/Ping" (grpc-protocol:grpc-stream-method s)))
    (ok (equal "Bearer a"
               (grpc-protocol:grpc-metadata-value
                (grpc-protocol:grpc-accept-stream-metadata s) "authorization"))))
  (ok (null (grpc-protocol:grpc-accept-stream-metadata
             (make-instance 'grpc-protocol:grpc-accept-stream
                            :channel nil :method "/x")))))
