// Round 28 AC6 peer: Go standard library net/http and crypto/tls serving the AC6 workload
// (INTERFACE.md): 1,000 filler routes plus /bench/json-decode-only and /bench/validated,
// as benchmarks/schema_contract_http_server.cr registers them.
package main

import (
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const fillerRouteCount = 1000

// requestContract mirrors Amber's RequestContract. Pointer fields tell a missing field
// from a zero value, since every field is required.
type requestContract struct {
	RequestID *string   `json:"request_id"`
	AccountID *string   `json:"account_id"`
	Email     *string   `json:"email"`
	Quantity  *int32    `json:"quantity"`
	Active    *bool     `json:"active"`
	Priority  *int32    `json:"priority"`
	Tags      *[]string `json:"tags"`
	Note      *string   `json:"note"`
}

// acknowledgement is the reply; its field order is the order Amber writes.
type acknowledgement struct {
	RequestID string `json:"request_id"`
	AccountID string `json:"account_id"`
	Quantity  int32  `json:"quantity"`
	Active    bool   `json:"active"`
	TagCount  int    `json:"tag_count"`
}

// decodeContract reads the body into a requestContract, refusing unknown fields,
// trailing data and missing fields.
func decodeContract(r *http.Request) (*requestContract, bool) {
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	var contract requestContract
	if err := decoder.Decode(&contract); err != nil {
		return nil, false
	}
	if _, err := decoder.Token(); err != io.EOF {
		return nil, false
	}
	if contract.RequestID == nil || contract.AccountID == nil || contract.Email == nil || contract.Quantity == nil ||
		contract.Active == nil || contract.Priority == nil || contract.Tags == nil || contract.Note == nil {
		return nil, false
	}
	return &contract, true
}

// valid applies RequestContract's rules: request_id 20..40 characters, account_id a UUID,
// email Amber's loose email shape, quantity 1..100, priority one of 1, 2, 3, note at most 200.
func (contract *requestContract) valid() bool {
	idLength := utf8.RuneCountInString(*contract.RequestID)
	if idLength < 20 || idLength > 40 {
		return false
	}
	if !uuidText(*contract.AccountID) || !looseEmail(*contract.Email) {
		return false
	}
	if *contract.Quantity < 1 || *contract.Quantity > 100 {
		return false
	}
	if *contract.Priority < 1 || *contract.Priority > 3 {
		return false
	}
	return utf8.RuneCountInString(*contract.Note) <= 200
}

// uuidText accepts what Crystal's UUID.new(String) accepts: 36-character hyphenated,
// 32 hex digits, or the urn:uuid: form.
func uuidText(text string) bool {
	switch len(text) {
	case 45:
		if !strings.HasPrefix(text, "urn:uuid:") {
			return false
		}
		text = text[9:]
		fallthrough
	case 36:
		for index := 0; index < 36; index++ {
			switch index {
			case 8, 13, 18, 23:
				if text[index] != '-' {
					return false
				}
			default:
				if !hexDigit(text[index]) {
					return false
				}
			}
		}
		return true
	case 32:
		for index := 0; index < 32; index++ {
			if !hexDigit(text[index]) {
				return false
			}
		}
		return true
	}
	return false
}

func hexDigit(b byte) bool {
	return (b >= '0' && b <= '9') || (b >= 'a' && b <= 'f') || (b >= 'A' && b <= 'F')
}

// looseEmail is Amber::Support::TextFormats.loose_email?: one @, a non-empty local part,
// no whitespace, and a dot in the domain after its first character and before its last.
func looseEmail(text string) bool {
	at := strings.IndexByte(text, '@')
	if at <= 0 || at == len(text)-1 {
		return false
	}
	domain := text[at+1:]
	if strings.IndexByte(domain, '@') >= 0 || strings.IndexFunc(text, unicode.IsSpace) >= 0 {
		return false
	}
	dot := strings.IndexByte(domain[1:], '.')
	return dot >= 0 && dot+2 < len(domain)
}

func writeAcknowledgement(w http.ResponseWriter, contract *requestContract) {
	body, err := json.Marshal(acknowledgement{
		RequestID: *contract.RequestID,
		AccountID: *contract.AccountID,
		Quantity:  *contract.Quantity,
		Active:    *contract.Active,
		TagCount:  len(*contract.Tags),
	})
	if err != nil {
		http.Error(w, "", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	w.Write(body)
}

func validated(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	contract, ok := decodeContract(r)
	if !ok || !contract.valid() {
		w.WriteHeader(http.StatusUnprocessableEntity)
		return
	}
	writeAcknowledgement(w, contract)
}

func jsonDecodeOnly(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	contract, ok := decodeContract(r)
	if !ok {
		w.WriteHeader(http.StatusUnprocessableEntity)
		return
	}
	writeAcknowledgement(w, contract)
}

func filler(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain")
	w.Write([]byte("unused"))
}

func routes() *http.ServeMux {
	mux := http.NewServeMux()
	for index := 0; index < fillerRouteCount; index++ {
		mux.HandleFunc(fmt.Sprintf("GET /bench/filler/%d/{id}", index), filler)
	}
	mux.HandleFunc("POST /bench/json-decode-only", jsonDecodeOnly)
	mux.HandleFunc("POST /bench/validated", validated)
	return mux
}

func environment(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}

func main() {
	mode := environment("MODE", "tls")
	bind := environment("BIND", "0.0.0.0")
	if mode == "plain" {
		bind = environment("BIND", "127.0.0.1")
	}
	port, err := strconv.Atoi(environment("PORT", "41021"))
	if err != nil {
		log.Fatalf("PORT: %v", err)
	}

	protocols := new(http.Protocols)
	protocols.SetHTTP1(true) // the T1 transport is HTTP/1.1; ALPN offers http/1.1 only
	server := &http.Server{
		Handler:           routes(),
		Protocols:         protocols,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       10 * time.Minute, // idle cells hold keep-alive connections for minutes
		MaxHeaderBytes:    1 << 16,
		ErrorLog:          log.New(io.Discard, "", 0), // no per-connection logging (TLS probes)
	}

	listener, err := net.Listen("tcp", net.JoinHostPort(bind, strconv.Itoa(port)))
	if err != nil {
		log.Fatalf("listen: %v", err)
	}
	switch mode {
	case "tls":
		certificate, err := tls.LoadX509KeyPair(os.Getenv("TLS_CERT"), os.Getenv("TLS_KEY"))
		if err != nil {
			log.Fatalf("TLS_CERT/TLS_KEY: %v", err)
		}
		// TLS 1.3 only. Go picks TLS_AES_128_GCM_SHA256 first on CPUs with AES hardware; the
		// TLS 1.3 suites are not configurable. X25519 first, then P-256.
		server.TLSConfig = &tls.Config{
			Certificates:     []tls.Certificate{certificate},
			MinVersion:       tls.VersionTLS13,
			MaxVersion:       tls.VersionTLS13,
			CurvePreferences: []tls.CurveID{tls.X25519, tls.CurveP256},
		}
		fmt.Printf("READY %s transport=https framework=go-nethttp\n", listener.Addr())
		err = server.ServeTLS(listener, "", "")
	case "plain":
		fmt.Printf("READY %s transport=http framework=go-nethttp\n", listener.Addr())
		err = server.Serve(listener)
	default:
		log.Fatalf("MODE must be tls or plain, got %q", mode)
	}
	if err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
}
