;; title: trade-finance-coordinator
;; version: 1.0.0
;; summary: Digitized letter of credit and trade finance platform
;; description: Issue digital letters of credit, verify shipping documents, release payments upon conditions, and manage trade workflows

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-lc-expired (err u104))
(define-constant err-lc-not-active (err u105))
(define-constant err-already-submitted (err u106))
(define-constant err-docs-incomplete (err u107))
(define-constant err-payment-released (err u108))
(define-constant err-invalid-status (err u109))

;; L/C status constants
(define-constant status-draft u1)
(define-constant status-issued u2)
(define-constant status-documents-submitted u3)
(define-constant status-documents-verified u4)
(define-constant status-payment-released u5)
(define-constant status-completed u6)
(define-constant status-expired u7)
(define-constant status-disputed u8)

;; Document type constants
(define-constant doc-bill-of-lading u1)
(define-constant doc-commercial-invoice u2)
(define-constant doc-packing-list u3)
(define-constant doc-certificate-origin u4)
(define-constant doc-insurance-cert u5)

;; Data Variables
(define-data-var lc-nonce uint u0)
(define-data-var total-value uint u0)
(define-data-var total-released uint u0)

;; Data Maps

;; Letter of Credit details
(define-map letters-of-credit
  uint
  {
    importer: principal,
    exporter: principal,
    issuing-bank: principal,
    amount: uint,
    goods-description: (string-ascii 200),
    shipment-deadline: uint,
    expiry-date: uint,
    status: uint,
    created-at: uint,
    payment-released: bool
  }
)

;; Document submissions
(define-map documents
  { lc-id: uint, doc-type: uint }
  {
    document-hash: (buff 32),
    submitted-by: principal,
    submitted-at: uint,
    verified: bool,
    verified-by: (optional principal),
    verified-at: (optional uint)
  }
)

;; Required documents per L/C
(define-map required-documents
  { lc-id: uint, doc-type: uint }
  { required: bool }
)

;; L/C parties' roles
(define-map lc-parties
  { lc-id: uint, party: principal }
  { role: (string-ascii 50) }
)

;; Trade statistics
(define-map trade-stats
  principal
  {
    lcs-created: uint,
    lcs-fulfilled: uint,
    total-traded: uint
  }
)

;; Private Functions

(define-private (is-lc-expired (lc-id uint))
  (match (map-get? letters-of-credit lc-id)
    lc (> stacks-block-height (get expiry-date lc))
    true
  )
)

(define-private (all-docs-verified (lc-id uint))
  (and
    (default-to false (get verified (map-get? documents { lc-id: lc-id, doc-type: doc-bill-of-lading })))
    (default-to false (get verified (map-get? documents { lc-id: lc-id, doc-type: doc-commercial-invoice })))
    (default-to false (get verified (map-get? documents { lc-id: lc-id, doc-type: doc-packing-list })))
  )
)

(define-private (update-trade-stats (party principal) (amount uint) (completed bool))
  (let
    (
      (stats (default-to
        { lcs-created: u0, lcs-fulfilled: u0, total-traded: u0 }
        (map-get? trade-stats party)
      ))
    )
    (map-set trade-stats party
      {
        lcs-created: (+ (get lcs-created stats) u1),
        lcs-fulfilled: (if completed (+ (get lcs-fulfilled stats) u1) (get lcs-fulfilled stats)),
        total-traded: (+ (get total-traded stats) amount)
      }
    )
  )
)

;; Public Functions

;; Issue a new letter of credit
(define-public (issue-lc
    (exporter principal)
    (amount uint)
    (goods-description (string-ascii 200))
    (shipment-deadline uint)
    (expiry-date uint)
  )
  (let
    (
      (lc-id (+ (var-get lc-nonce) u1))
      (issuing-bank tx-sender)
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> expiry-date stacks-block-height) err-lc-expired)
    (asserts! (> shipment-deadline stacks-block-height) err-lc-expired)
    
    ;; Transfer funds to escrow
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Create L/C
    (map-set letters-of-credit lc-id
      {
        importer: tx-sender,
        exporter: exporter,
        issuing-bank: issuing-bank,
        amount: amount,
        goods-description: goods-description,
        shipment-deadline: shipment-deadline,
        expiry-date: expiry-date,
        status: status-issued,
        created-at: stacks-block-height,
        payment-released: false
      }
    )
    
    ;; Set required documents
    (map-set required-documents { lc-id: lc-id, doc-type: doc-bill-of-lading } { required: true })
    (map-set required-documents { lc-id: lc-id, doc-type: doc-commercial-invoice } { required: true })
    (map-set required-documents { lc-id: lc-id, doc-type: doc-packing-list } { required: true })
    
    ;; Update statistics
    (var-set total-value (+ (var-get total-value) amount))
    (update-trade-stats tx-sender amount false)
    (var-set lc-nonce lc-id)
    
    (ok lc-id)
  )
)

;; Submit shipping document
(define-public (submit-document
    (lc-id uint)
    (doc-type uint)
    (document-hash (buff 32))
  )
  (let
    (
      (lc (unwrap! (map-get? letters-of-credit lc-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get exporter lc)) err-unauthorized)
    (asserts! (is-eq (get status lc) status-issued) err-invalid-status)
    (asserts! (not (is-lc-expired lc-id)) err-lc-expired)
    (asserts! (is-none (map-get? documents { lc-id: lc-id, doc-type: doc-type })) err-already-submitted)
    
    ;; Submit document
    (map-set documents
      { lc-id: lc-id, doc-type: doc-type }
      {
        document-hash: document-hash,
        submitted-by: tx-sender,
        submitted-at: stacks-block-height,
        verified: false,
        verified-by: none,
        verified-at: none
      }
    )
    
    ;; Update L/C status
    (map-set letters-of-credit lc-id
      (merge lc { status: status-documents-submitted })
    )
    
    (ok true)
  )
)

;; Verify document (bank only)
(define-public (verify-document (lc-id uint) (doc-type uint))
  (let
    (
      (lc (unwrap! (map-get? letters-of-credit lc-id) err-not-found))
      (doc (unwrap! (map-get? documents { lc-id: lc-id, doc-type: doc-type }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuing-bank lc)) err-unauthorized)
    (asserts! (not (get verified doc)) err-already-submitted)
    
    ;; Mark document as verified
    (map-set documents
      { lc-id: lc-id, doc-type: doc-type }
      (merge doc {
        verified: true,
        verified-by: (some tx-sender),
        verified-at: (some stacks-block-height)
      })
    )
    
    ;; Update L/C status if all documents verified
    (if (all-docs-verified lc-id)
      (map-set letters-of-credit lc-id
        (merge lc { status: status-documents-verified })
      )
      true
    )
    
    (ok true)
  )
)

;; Release payment to exporter
(define-public (release-payment (lc-id uint))
  (let
    (
      (lc (unwrap! (map-get? letters-of-credit lc-id) err-not-found))
      (amount (get amount lc))
      (exporter (get exporter lc))
    )
    (asserts! (is-eq tx-sender (get issuing-bank lc)) err-unauthorized)
    (asserts! (is-eq (get status lc) status-documents-verified) err-docs-incomplete)
    (asserts! (not (get payment-released lc)) err-payment-released)
    
    ;; Transfer payment to exporter
    (try! (as-contract (stx-transfer? amount tx-sender exporter)))
    
    ;; Update L/C status
    (map-set letters-of-credit lc-id
      (merge lc {
        status: status-payment-released,
        payment-released: true
      })
    )
    
    ;; Update statistics
    (var-set total-released (+ (var-get total-released) amount))
    (update-trade-stats exporter amount true)
    
    (ok amount)
  )
)

;; Complete L/C transaction
(define-public (complete-lc (lc-id uint))
  (let
    (
      (lc (unwrap! (map-get? letters-of-credit lc-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuing-bank lc)) err-unauthorized)
    (asserts! (is-eq (get status lc) status-payment-released) err-invalid-status)
    
    (ok (map-set letters-of-credit lc-id
      (merge lc { status: status-completed })
    ))
  )
)

;; Cancel L/C (refund importer)
(define-public (cancel-lc (lc-id uint))
  (let
    (
      (lc (unwrap! (map-get? letters-of-credit lc-id) err-not-found))
      (amount (get amount lc))
      (importer (get importer lc))
    )
    (asserts! (is-eq tx-sender (get issuing-bank lc)) err-unauthorized)
    (asserts! (or (is-eq (get status lc) status-issued)
                  (is-lc-expired lc-id)) err-invalid-status)
    
    ;; Refund importer
    (try! (as-contract (stx-transfer? amount tx-sender importer)))
    
    (ok (map-set letters-of-credit lc-id
      (merge lc { status: status-expired })
    ))
  )
)

;; Read-Only Functions

(define-read-only (get-lc (lc-id uint))
  (map-get? letters-of-credit lc-id)
)

(define-read-only (get-document (lc-id uint) (doc-type uint))
  (map-get? documents { lc-id: lc-id, doc-type: doc-type })
)

(define-read-only (get-trade-stats (party principal))
  (map-get? trade-stats party)
)

(define-read-only (get-lc-count)
  (var-get lc-nonce)
)

(define-read-only (get-total-value)
  (var-get total-value)
)

(define-read-only (get-total-released)
  (var-get total-released)
)

(define-read-only (check-lc-status (lc-id uint))
  (match (map-get? letters-of-credit lc-id)
    lc (ok {
      status: (get status lc),
      expired: (is-lc-expired lc-id),
      payment-released: (get payment-released lc),
      all-docs-verified: (all-docs-verified lc-id)
    })
    err-not-found
  )
)

