| Message | Operation | Native arm64 µs (released) | wasm µs before | wasm µs after | before / native | after / native | Within 2.5x |
|---|---|---:|---:|---:|---:|---:|---|
| game_update_200b | json_decode_tree | 1.09 | 3.52 | 1.53 | 3.25 | 1.41 | yes |
| game_update_200b | json_decode_typed | 0.93 | 3.62 | 1.52 | 3.90 | 1.64 | yes |
| game_update_200b | json_encode_tree | 0.57 | 2.59 | 1.14 | 4.53 | 2.00 | yes |
| game_update_200b | json_encode_typed | 0.55 | 2.49 | 1.07 | 4.50 | 1.94 | yes |
| game_update_200b | cbor_decode_tree | 0.77 | 2.25 | 1.19 | 2.91 | 1.54 | CBOR: faster |
| game_update_200b | cbor_encode_tree | 0.48 | 1.45 | 0.68 | 3.05 | 1.44 | CBOR: faster |
| record_2kb | json_decode_tree | 6.79 | 22.66 | 9.12 | 3.34 | 1.34 | yes |
| record_2kb | json_decode_typed | 6.68 | 23.48 | 9.05 | 3.51 | 1.36 | yes |
| record_2kb | json_encode_tree | 3.57 | 15.38 | 6.50 | 4.31 | 1.82 | yes |
| record_2kb | json_encode_typed | 3.48 | 14.84 | 6.13 | 4.26 | 1.76 | yes |
| record_2kb | cbor_decode_tree | 5.31 | 14.13 | 7.89 | 2.66 | 1.49 | CBOR: faster |
| record_2kb | cbor_encode_tree | 3.38 | 8.04 | 3.87 | 2.37 | 1.14 | CBOR: faster |
| list_50kb | json_decode_tree | 211.31 | 667.27 | 274.81 | 3.16 | 1.30 | yes |
| list_50kb | json_decode_typed | 181.94 | 702.29 | 270.45 | 3.86 | 1.49 | yes |
| list_50kb | json_encode_tree | 100.35 | 534.86 | 221.82 | 5.33 | 2.21 | yes |
| list_50kb | json_encode_typed | 95.37 | 509.09 | 206.55 | 5.34 | 2.17 | yes |
| list_50kb | cbor_decode_tree | 209.72 | 502.71 | 275.35 | 2.40 | 1.31 | CBOR: faster |
| list_50kb | cbor_encode_tree | 109.22 | 292.26 | 136.11 | 2.68 | 1.25 | CBOR: faster |
