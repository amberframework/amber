## T2-Dnew-P1-C256-S1-R1002-KXmlkem (pair1, pair2, pair3; 19.95 / 19.87 / 19.93 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| allocation and garbage collection | 29.0% | 26.1-29.8% |
| kernel: network, syscalls and the virtual NIC | 20.8% | 20.7-22.1% |
| JSON, CBOR and schema | 15.3% | 12.0-15.9% |
| HTTP/2 framing and streams | 10.9% | 9.8-10.9% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 7.2% | 7.2-7.5% |
| fibers and scheduling | 6.3% | 5.5-6.5% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 5.8% | 5.2-7.0% |
| Amber pipeline and controller (other) | 2.7% | 2.3-3.0% |
| HTTP/1.1 parse and serialize, request and header objects | 1.4% | 1.2-2.0% |
| HPACK | 0.9% | 0.9-1.2% |
| routing and parameters | 0.8% | 0.6-1.1% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| allocation and garbage collection | `GC_mark_from` | 7.32% |
| allocation and garbage collection | `GC_malloc_kind` | 3.01% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate_fields` | 2.81% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 2.81% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 2.76% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 2.64% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 2.34% |
| fibers and scheduling | `Fiber::swapcontext` | 2.13% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 2.11% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `~procProc` | 1.88% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 1.84% |
| allocation and garbage collection | `GC_generic_malloc_many` | 1.83% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 1.78% |
| fibers and scheduling | `Channel` | 1.59% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 1.57% |
| HTTP/2 framing and streams | `Mica::HTTP2::Connection#handle_frame` | 1.52% |
| HTTP/2 framing and streams | `Amber::HTTP2::ServeConnection#receive` | 1.51% |
| allocation and garbage collection | `GC_reclaim_generic` | 1.41% |
| HTTP/2 framing and streams | `Mica::HTTP2::Connection#write_header_block` | 1.30% |
| allocation and garbage collection | `GC_mark_some` | 1.16% |
| HTTP/2 framing and streams | `Amber::HTTP2::ServeConnection#write_outbound` | 1.10% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `~proc2Proc` | 1.10% |
| allocation and garbage collection | `GC_header_cache_miss` | 1.06% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#read_ahead` | 1.05% |
| allocation and garbage collection | `GC_push_all_eager` | 0.98% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#write_content` | 0.96% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#respond_with` | 0.88% |
| allocation and garbage collection | `GC_free` | 0.83% |
| kernel: network, syscalls and the virtual NIC | `read` | 0.81% |
| fibers and scheduling | `Fiber::ExecutionContext::Parallel::Scheduler#try_resume` | 0.74% |

## T2-Dnew-P1-C256-S1-R1002-KXx25519 (pair3; 19.89 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| allocation and garbage collection | 29.8% | 29.8-29.8% |
| kernel: network, syscalls and the virtual NIC | 20.9% | 20.9-20.9% |
| JSON, CBOR and schema | 14.1% | 14.1-14.1% |
| HTTP/2 framing and streams | 11.2% | 11.2-11.2% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 6.8% | 6.8-6.8% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 5.9% | 5.9-5.9% |
| fibers and scheduling | 5.6% | 5.6-5.6% |
| Amber pipeline and controller (other) | 2.6% | 2.6-2.6% |
| HTTP/1.1 parse and serialize, request and header objects | 1.4% | 1.4-1.4% |
| routing and parameters | 0.9% | 0.9-0.9% |
| HPACK | 0.8% | 0.8-0.8% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| allocation and garbage collection | `GC_mark_from` | 8.48% |
| allocation and garbage collection | `GC_malloc_kind` | 3.15% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 2.74% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 2.74% |
| allocation and garbage collection | `GC_generic_malloc_many` | 2.59% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 2.59% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 2.59% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate_fields` | 2.39% |
| HTTP/2 framing and streams | `Mica::HTTP2::Connection#write_header_block` | 2.03% |
| fibers and scheduling | `Fiber::swapcontext` | 1.98% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 1.93% |
| HTTP/2 framing and streams | `Amber::HTTP2::ServeConnection#receive` | 1.63% |
| allocation and garbage collection | `GC_reclaim_generic` | 1.57% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `~procProc` | 1.52% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 1.47% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 1.42% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 1.42% |
| HTTP/2 framing and streams | `Mica::HTTP2::Connection#handle_frame` | 1.37% |
| fibers and scheduling | `Channel` | 1.32% |
| HTTP/2 framing and streams | `Amber::HTTP2::ServeConnection#write_outbound` | 1.32% |
| allocation and garbage collection | `GC_push_all_eager` | 1.17% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `~proc2Proc` | 1.07% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#read_ahead` | 1.02% |
| allocation and garbage collection | `GC_mark_some` | 1.02% |
| allocation and garbage collection | `GC_free` | 0.96% |
| kernel: network, syscalls and the virtual NIC | `read` | 0.91% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#respond_with` | 0.91% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::absorb_closing_blocks` | 0.81% |
| allocation and garbage collection | `GC_clear_stack_inner` | 0.81% |
| JSON, CBOR and schema | `JSON::Lexer#next_token` | 0.81% |

## T2-Dnew-P1-C256-S10-R1002-KXmlkem (pair1, pair2, pair3; 19.93 / 19.95 / 19.96 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| allocation and garbage collection | 43.5% | 37.9-51.9% |
| JSON, CBOR and schema | 18.6% | 17.5-24.2% |
| kernel: network, syscalls and the virtual NIC | 9.3% | 8.7-10.3% |
| HTTP/2 framing and streams | 7.8% | 6.4-7.9% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 7.3% | 5.5-7.8% |
| Amber pipeline and controller (other) | 3.8% | 3.1-4.0% |
| fibers and scheduling | 2.5% | 2.1-2.8% |
| HTTP/1.1 parse and serialize, request and header objects | 1.9% | 1.8-2.4% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 1.8% | 1.3-1.9% |
| routing and parameters | 1.4% | 0.9-1.5% |
| HPACK | 0.6% | 0.6-0.8% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| allocation and garbage collection | `GC_mark_from` | 12.32% |
| allocation and garbage collection | `GC_generic_malloc_many` | 3.97% |
| allocation and garbage collection | `GC_malloc_kind` | 3.97% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 3.87% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 3.59% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate_fields` | 3.58% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 3.46% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 3.29% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 3.28% |
| allocation and garbage collection | `GC_reclaim_generic` | 2.87% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 2.78% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `~procProc` | 2.16% |
| allocation and garbage collection | `GC_header_cache_miss` | 1.86% |
| allocation and garbage collection | `GC_mark_some` | 1.60% |
| allocation and garbage collection | `GC_push_all_eager` | 1.49% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#respond_with` | 1.21% |
| JSON, CBOR and schema | `JSON::Lexer#next_token` | 1.15% |
| allocation and garbage collection | `GC_free` | 1.12% |
| allocation and garbage collection | `GC_generic_malloc` | 1.10% |
| HTTP/2 framing and streams | `Amber::HTTP2::ServeConnection#receive` | 1.10% |
| allocation and garbage collection | `GC_find_header` | 1.10% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 1.06% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 1.01% |
| fibers and scheduling | `Fiber::swapcontext` | 0.89% |
| HTTP/2 framing and streams | `Mica::HTTP2::Connection#handle_frame` | 0.83% |
| allocation and garbage collection | `GC_clear_stack_inner` | 0.78% |
| allocation and garbage collection | `GC_clear_hdr_marks` | 0.78% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::BaselineController#parse_request_body` | 0.73% |
| HTTP/2 framing and streams | `Amber::HTTP2::RequestBody#read` | 0.72% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#most_acceptable_format` | 0.64% |

## T2-Dnew-P1-C256-S10-R1002-KXx25519 (pair1, pair2, pair3; 19.95 / 19.95 / 19.95 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| allocation and garbage collection | 37.6% | 36.4-39.8% |
| JSON, CBOR and schema | 22.3% | 20.9-24.8% |
| kernel: network, syscalls and the virtual NIC | 10.0% | 9.1-10.5% |
| HTTP/2 framing and streams | 7.8% | 7.1-8.9% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 6.9% | 6.6-7.1% |
| Amber pipeline and controller (other) | 4.3% | 3.9-4.4% |
| fibers and scheduling | 3.7% | 3.4-3.7% |
| HTTP/1.1 parse and serialize, request and header objects | 2.6% | 2.6-2.6% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 2.1% | 1.4-2.5% |
| routing and parameters | 1.4% | 1.3-1.8% |
| HPACK | 0.7% | 0.7-1.0% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| allocation and garbage collection | `GC_mark_from` | 8.64% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 4.69% |
| allocation and garbage collection | `GC_malloc_kind` | 4.29% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 4.15% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate_fields` | 4.05% |
| allocation and garbage collection | `GC_generic_malloc_many` | 3.76% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 3.48% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 3.17% |
| allocation and garbage collection | `GC_reclaim_generic` | 2.87% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 2.31% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 2.01% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `~procProc` | 1.82% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#respond_with` | 1.43% |
| allocation and garbage collection | `GC_header_cache_miss` | 1.43% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 1.28% |
| fibers and scheduling | `Fiber::swapcontext` | 1.25% |
| allocation and garbage collection | `GC_free` | 1.23% |
| allocation and garbage collection | `GC_find_header` | 1.23% |
| allocation and garbage collection | `GC_mark_some` | 1.22% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 1.18% |
| JSON, CBOR and schema | `JSON::Lexer#next_token` | 1.03% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#most_acceptable_format` | 1.00% |
| HTTP/2 framing and streams | `Amber::HTTP2::ServeConnection#receive` | 0.93% |
| JSON, CBOR and schema | `Amber::Schema::Parser::ParserRegistry::normalize_content_type` | 0.84% |
| HTTP/2 framing and streams | `Mica::HTTP2::Connection#handle_frame` | 0.83% |
| allocation and garbage collection | `GC_clear_stack_inner` | 0.79% |
| allocation and garbage collection | `GC_realloc` | 0.79% |
| allocation and garbage collection | `GC_push_all_eager` | 0.76% |
| HTTP/2 framing and streams | `Amber::HTTP2::RequestBody#read` | 0.76% |
| allocation and garbage collection | `GC_generic_malloc` | 0.76% |

## T1-Dnew-P1-C256-R1002-KXmlkem (pair1, pair2, pair3; 19.95 / 19.95 / 19.95 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 28.3% | 24.6-28.5% |
| allocation and garbage collection | 25.1% | 23.0-31.8% |
| JSON, CBOR and schema | 18.3% | 15.3-20.3% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 10.9% | 9.6-11.4% |
| HTTP/1.1 parse and serialize, request and header objects | 7.6% | 7.4-8.9% |
| Amber pipeline and controller (other) | 3.6% | 3.5-3.8% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 3.3% | 2.7-3.4% |
| fibers and scheduling | 1.5% | 1.5-1.8% |
| routing and parameters | 1.0% | 1.0-1.0% |
| HTTP/2 framing and streams | 0.4% | 0.1-0.5% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| allocation and garbage collection | `GC_mark_from` | 6.64% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 3.58% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 3.55% |
| allocation and garbage collection | `GC_malloc_kind` | 3.49% |
| HTTP/1.1 parse and serialize, request and header objects | `HTTP::Server::RequestProcessor#process` | 3.15% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate_fields` | 3.14% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 3.14% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 2.85% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 2.73% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 2.21% |
| allocation and garbage collection | `GC_generic_malloc_many` | 2.01% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 1.84% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#read_ahead` | 1.67% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#respond_with` | 1.61% |
| allocation and garbage collection | `GC_reclaim_generic` | 1.42% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 1.33% |
| kernel: network, syscalls and the virtual NIC | `read` | 1.27% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::encrypt_counter_singles` | 1.11% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::absorb_with_one_reduction` | 1.10% |
| allocation and garbage collection | `GC_push_all_eager` | 0.98% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::BaselineController#parse_request_body` | 0.98% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#write_content` | 0.94% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::absorb_closing_blocks` | 0.89% |
| allocation and garbage collection | `GC_free` | 0.86% |
| JSON, CBOR and schema | `JSON::Lexer#next_token` | 0.85% |
| kernel: network, syscalls and the virtual NIC | `do_syscall_64` | 0.79% |
| kernel: network, syscalls and the virtual NIC | `_raw_spin_unlock_irqrestore` | 0.76% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::Socket#write` | 0.76% |
| HTTP/1.1 parse and serialize, request and header objects | `HTTP::Headers#unsafe_add` | 0.74% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#most_acceptable_format` | 0.69% |

## T1-Dnew-P1-C256-R1002-KXx25519 (pair1, pair2, pair3; 19.95 / 19.95 / 19.93 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| allocation and garbage collection | 34.5% | 22.8-39.0% |
| kernel: network, syscalls and the virtual NIC | 25.6% | 21.9-28.4% |
| JSON, CBOR and schema | 15.8% | 14.4-21.8% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 9.1% | 9.1-10.1% |
| HTTP/1.1 parse and serialize, request and header objects | 7.0% | 6.5-8.7% |
| Amber pipeline and controller (other) | 3.7% | 3.4-3.7% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 2.2% | 1.9-2.3% |
| fibers and scheduling | 1.5% | 1.2-1.6% |
| routing and parameters | 1.1% | 0.8-1.4% |
| HTTP/2 framing and streams | 0.2% | 0.2-0.3% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| allocation and garbage collection | `GC_mark_from` | 11.13% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 3.58% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 3.55% |
| HTTP/1.1 parse and serialize, request and header objects | `HTTP::Server::RequestProcessor#process` | 3.22% |
| allocation and garbage collection | `GC_malloc_kind` | 3.10% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 3.02% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate_fields` | 3.01% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 2.96% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 2.67% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 2.31% |
| allocation and garbage collection | `GC_reclaim_generic` | 2.25% |
| allocation and garbage collection | `GC_generic_malloc_many` | 2.01% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 1.86% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#respond_with` | 1.54% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#read_ahead` | 1.47% |
| allocation and garbage collection | `GC_push_all_eager` | 1.47% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 1.13% |
| kernel: network, syscalls and the virtual NIC | `read` | 1.12% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::BaselineController#parse_request_body` | 0.98% |
| allocation and garbage collection | `GC_header_cache_miss` | 0.95% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::absorb_with_one_reduction` | 0.94% |
| allocation and garbage collection | `GC_free` | 0.84% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::encrypt_counter_singles` | 0.79% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::RecordLayer#write_content` | 0.79% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::Crypto::V1::GaloisCounterModeWithProcessorInstructions::absorb_closing_blocks` | 0.79% |
| kernel: network, syscalls and the virtual NIC | `_raw_spin_unlock_irqrestore` | 0.74% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `Beryl::TLS::Socket#write` | 0.71% |
| JSON, CBOR and schema | `JSON::Lexer#next_token` | 0.71% |
| JSON, CBOR and schema | `Amber::Schema::Parser::ParserRegistry::normalize_content_type` | 0.64% |
| fibers and scheduling | `Fiber::swapcontext` | 0.63% |

## T1-Dold-P1-C256-R1002-KXx25519 (pair1, pair2, pair3; 19.96 / 19.95 / 19.95 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 26.9% | 26.2-27.6% |
| allocation and garbage collection | 20.1% | 18.5-22.5% |
| JSON, CBOR and schema | 17.4% | 17.3-20.1% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 16.4% | 15.6-16.5% |
| HTTP/1.1 parse and serialize, request and header objects | 9.0% | 7.9-9.4% |
| Amber pipeline and controller (other) | 4.2% | 3.2-4.3% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 3.1% | 2.9-3.8% |
| fibers and scheduling | 1.5% | 0.8-1.5% |
| routing and parameters | 1.1% | 1.0-1.2% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HTTP/2 framing and streams | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

| Bucket | Naming frame | Mean share of CPU |
|---|---|---:|
| TLS record work (AES-GCM, record layer, TLS socket IO) | `[libssl.so.3]` | 7.26% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `[libcrypto.so.3]` | 6.68% |
| JSON, CBOR and schema | `Amber::Schema::Definition#validate` | 5.37% |
| allocation and garbage collection | `GC_malloc_kind` | 3.90% |
| HTTP/1.1 parse and serialize, request and header objects | `HTTP::Server::RequestProcessor#process` | 3.83% |
| Amber pipeline and controller (other) | `Amber::Pipe::Pipeline#call` | 3.81% |
| kernel: network, syscalls and the virtual NIC | `iowrite16` | 3.47% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | `[libc.so.6]` | 2.78% |
| allocation and garbage collection | `GC_mark_from` | 2.70% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#consume_string` | 2.41% |
| kernel: network, syscalls and the virtual NIC | `handle_softirqs` | 1.91% |
| allocation and garbage collection | `GC_push_all_eager` | 1.49% |
| JSON, CBOR and schema | `Amber::Benchmarks::SchemaContractHTTP::ValidatedController#create` | 1.49% |
| JSON, CBOR and schema | `JSON::Lexer::StringBased#next_char` | 1.45% |
| allocation and garbage collection | `GC_generic_malloc_many` | 1.26% |
| kernel: network, syscalls and the virtual NIC | `read` | 1.06% |
| HTTP/1.1 parse and serialize, request and header objects | `HTTP::Server::Response#write_headers` | 1.01% |
| allocation and garbage collection | `GC_allochblk_nth` | 1.01% |
| allocation and garbage collection | `GC_free` | 0.98% |
| JSON, CBOR and schema | `JSON::Lexer#next_token` | 0.94% |
| allocation and garbage collection | `GC_mark_and_push_stack` | 0.90% |
| JSON, CBOR and schema | `Amber::Schema::Parser::ParserRegistry::parse_request` | 0.81% |
| JSON, CBOR and schema | `JSON::Parser#parse_object` | 0.79% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | `EVP_CIPHER_CTX_get_iv_length` | 0.78% |
| kernel: network, syscalls and the virtual NIC | `_raw_spin_unlock_irqrestore` | 0.78% |
| allocation and garbage collection | `GC_install_header` | 0.76% |
| HTTP/1.1 parse and serialize, request and header objects | `HTTP::Server::Response#reset` | 0.71% |
| allocation and garbage collection | `GC_build_fl` | 0.71% |
| kernel: network, syscalls and the virtual NIC | `__fdget_pos` | 0.66% |
| allocation and garbage collection | `GC_apply_to_all_blocks` | 0.64% |

Files read:
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S1-R1002-KXmlkem/pair1-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S1-R1002-KXmlkem/pair2-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S1-R1002-KXmlkem/pair3-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S1-R1002-KXx25519/pair3-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXmlkem/pair1-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXmlkem/pair2-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXmlkem/pair3-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXx25519/pair1-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXx25519/pair2-profile/perf.folded
- ../AC3/ac3-202612041401/T2-Dnew-P1-C256-S10-R1002-KXx25519/pair3-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dnew-P1-C256-R1002-KXmlkem/pair1-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dnew-P1-C256-R1002-KXmlkem/pair2-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dnew-P1-C256-R1002-KXmlkem/pair3-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dnew-P1-C256-R1002-KXx25519/pair1-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dnew-P1-C256-R1002-KXx25519/pair2-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dnew-P1-C256-R1002-KXx25519/pair3-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dold-P1-C256-R1002-KXx25519/pair1-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dold-P1-C256-R1002-KXx25519/pair2-profile/perf.folded
- ../AC3/ac3-202612041506/T1-Dold-P1-C256-R1002-KXx25519/pair3-profile/perf.folded
