## T1-Dnew9-P1-C16-R1002-after-KXmlkem (pair1, pair2; 12.88 / 7.82 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 30.1% | 27.4-32.8% |
| allocation and garbage collection | 20.1% | 19.0-21.1% |
| JSON, CBOR and schema | 18.4% | 18.0-18.8% |
| Amber pipeline and controller (other) | 13.4% | 12.2-14.5% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 8.3% | 7.6-8.9% |
| HTTP/1.1 parse and serialize, request and header objects | 5.5% | 5.0-6.0% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 2.4% | 1.6-3.1% |
| fibers and scheduling | 1.5% | 1.3-1.6% |
| routing and parameters | 0.6% | 0.5-0.7% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HTTP/2 framing and streams | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

## T1-Dnew9-P1-C16-R1002-before-KXmlkem (pair1, pair2; 10.54 / 12.04 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 30.5% | 27.2-33.7% |
| JSON, CBOR and schema | 20.6% | 20.5-20.6% |
| allocation and garbage collection | 18.3% | 15.4-21.1% |
| Amber pipeline and controller (other) | 13.5% | 12.9-14.1% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 8.4% | 7.3-9.5% |
| HTTP/1.1 parse and serialize, request and header objects | 3.7% | 3.5-3.9% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 2.7% | 2.2-3.2% |
| fibers and scheduling | 1.6% | 1.3-1.8% |
| routing and parameters | 0.9% | 0.4-1.4% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HTTP/2 framing and streams | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

## T2-Dnew9-P1-C16-S1-R1002-after-KXmlkem (pair1, pair2; 11.15 / 11.63 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 30.0% | 29.5-30.4% |
| allocation and garbage collection | 19.0% | 18.9-19.0% |
| JSON, CBOR and schema | 18.0% | 17.1-18.9% |
| HTTP/2 framing and streams | 12.2% | 11.0-13.4% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 8.1% | 7.8-8.3% |
| Amber pipeline and controller (other) | 3.8% | 3.2-4.3% |
| HTTP/1.1 parse and serialize, request and header objects | 3.0% | 2.9-3.1% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 1.9% | 0.7-3.0% |
| HPACK | 1.8% | 1.6-2.0% |
| fibers and scheduling | 1.6% | 1.5-1.6% |
| routing and parameters | 0.9% | 0.8-1.0% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

## T2-Dnew9-P1-C16-S1-R1002-before-KXmlkem (pair1, pair2; 10.23 / 12.3 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 33.5% | 29.6-37.4% |
| JSON, CBOR and schema | 19.2% | 18.3-20.1% |
| allocation and garbage collection | 17.2% | 15.0-19.3% |
| HTTP/2 framing and streams | 11.2% | 10.9-11.4% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 6.3% | 5.7-6.8% |
| Amber pipeline and controller (other) | 3.9% | 3.6-4.1% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 2.8% | 2.5-3.0% |
| HTTP/1.1 parse and serialize, request and header objects | 2.4% | 2.2-2.6% |
| HPACK | 1.4% | 0.9-1.8% |
| fibers and scheduling | 1.4% | 1.2-1.5% |
| routing and parameters | 1.2% | 0.9-1.5% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

Files read:
- ../H2F-6/h2f6ss-202612080146/T1-Dnew9-P1-C16-R1002-after-KXmlkem/pair1-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T1-Dnew9-P1-C16-R1002-after-KXmlkem/pair2-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T1-Dnew9-P1-C16-R1002-before-KXmlkem/pair1-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T1-Dnew9-P1-C16-R1002-before-KXmlkem/pair2-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T2-Dnew9-P1-C16-S1-R1002-after-KXmlkem/pair1-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T2-Dnew9-P1-C16-S1-R1002-after-KXmlkem/pair2-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T2-Dnew9-P1-C16-S1-R1002-before-KXmlkem/pair1-profile/perf.folded
- ../H2F-6/h2f6ss-202612080146/T2-Dnew9-P1-C16-S1-R1002-before-KXmlkem/pair2-profile/perf.folded
