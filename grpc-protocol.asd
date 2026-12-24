(defsystem "grpc-protocol"
  :version "0.3.0"
  :description "CLOS gRPC protocol for cl-stack (not JSON-RPC)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on
  ((:version "encoding-protocol" "0.13.0"))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "conditions")
               (:file "protocol"))
  :in-order-to ((test-op (test-op "grpc-protocol/tests"))))

(defsystem "grpc-protocol/tests"
  :depends-on ("grpc-protocol" (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))
  :properties (:cl-repo (:ci (:with ("dissect"))))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "protocol-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
