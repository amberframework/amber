## T1-Dnew9-P1-C16-R1002-after-KXmlkem (pair1, pair2; 19.94 / 19.95 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 30.4% | 27.9-32.9% |
| JSON, CBOR and schema | 21.6% | 20.8-22.4% |
| allocation and garbage collection | 21.2% | 19.8-22.5% |
| Amber pipeline and controller (other) | 12.3% | 11.7-12.9% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 6.5% | 6.1-6.8% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 3.7% | 2.5-4.9% |
| HTTP/1.1 parse and serialize, request and header objects | 3.3% | 2.9-3.6% |
| routing and parameters | 0.8% | 0.7-0.8% |
| fibers and scheduling | 0.5% | 0.3-0.6% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HTTP/2 framing and streams | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

## T1-Dnew9-P1-C16-R1002-before-KXmlkem (pair1, pair2; 19.92 / 19.95 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 32.0% | 30.4-33.6% |
| allocation and garbage collection | 20.4% | 17.7-23.1% |
| JSON, CBOR and schema | 20.3% | 20.0-20.6% |
| Amber pipeline and controller (other) | 11.5% | 10.3-12.6% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 7.0% | 6.6-7.3% |
| HTTP/1.1 parse and serialize, request and header objects | 4.1% | 3.9-4.2% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 3.7% | 3.0-4.3% |
| routing and parameters | 0.8% | 0.4-1.1% |
| fibers and scheduling | 0.5% | 0.3-0.6% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| HTTP/2 framing and streams | 0.0% | 0.0-0.0% |
| HPACK | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

## T2-Dnew9-P1-C16-S1-R1002-after-KXmlkem (pair1, pair2; 19.92 / 19.94 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 31.0% | 27.7-34.2% |
| allocation and garbage collection | 21.5% | 20.1-22.8% |
| JSON, CBOR and schema | 20.1% | 18.5-21.7% |
| HTTP/2 framing and streams | 9.9% | 9.5-10.2% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 5.4% | 4.9-5.9% |
| Amber pipeline and controller (other) | 4.1% | 3.6-4.5% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 3.2% | 2.5-3.8% |
| HTTP/1.1 parse and serialize, request and header objects | 2.7% | 2.7-2.7% |
| HPACK | 1.3% | 1.0-1.5% |
| routing and parameters | 0.7% | 0.6-0.8% |
| fibers and scheduling | 0.6% | 0.5-0.6% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

## T2-Dnew9-P1-C16-S1-R1002-before-KXmlkem (pair1, pair2; 19.92 / 19.93 CPU s sampled)

| Bucket | Share of CPU, median | Range over pairs |
|---|---:|---:|
| kernel: network, syscalls and the virtual NIC | 30.2% | 27.8-32.6% |
| allocation and garbage collection | 23.0% | 22.8-23.1% |
| JSON, CBOR and schema | 19.1% | 18.4-19.8% |
| HTTP/2 framing and streams | 10.6% | 10.2-11.1% |
| TLS record work (AES-GCM, record layer, TLS socket IO) | 5.1% | 4.9-5.3% |
| Amber pipeline and controller (other) | 3.9% | 3.3-4.5% |
| unattributed (no naming frame: libc, anonymous closures, core containers) | 3.5% | 2.4-4.5% |
| HTTP/1.1 parse and serialize, request and header objects | 2.4% | 2.1-2.7% |
| routing and parameters | 0.9% | 0.7-1.0% |
| HPACK | 0.9% | 0.8-0.9% |
| fibers and scheduling | 0.6% | 0.5-0.6% |
| ML-KEM (post-quantum key exchange) | 0.0% | 0.0-0.0% |
| TLS handshake (other) | 0.0% | 0.0-0.0% |
| X25519 and other handshake public-key math | 0.0% | 0.0-0.0% |

Files read:
- ../H2F-5/h2f5ss-202612070651/T1-Dnew9-P1-C16-R1002-after-KXmlkem/pair1-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T1-Dnew9-P1-C16-R1002-after-KXmlkem/pair2-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T1-Dnew9-P1-C16-R1002-before-KXmlkem/pair1-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T1-Dnew9-P1-C16-R1002-before-KXmlkem/pair2-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T2-Dnew9-P1-C16-S1-R1002-after-KXmlkem/pair1-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T2-Dnew9-P1-C16-S1-R1002-after-KXmlkem/pair2-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T2-Dnew9-P1-C16-S1-R1002-before-KXmlkem/pair1-profile/perf.folded
- ../H2F-5/h2f5ss-202612070651/T2-Dnew9-P1-C16-S1-R1002-before-KXmlkem/pair2-profile/perf.folded
