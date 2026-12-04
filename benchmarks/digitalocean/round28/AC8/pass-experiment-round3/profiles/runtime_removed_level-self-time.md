runtime_removed_level: 45249 samples at 200 µs

| self share | samples | function |
|---:|---:|---|
| 12.97% | 5867 | `(http://127.0.0.1:53604/codec_bench_worker.js)` |
| 12.48% | 5645 | `listOfOperations` |
| 7.92% | 3583 | `GC_mark_from` |
| 6.34% | 2869 | `*JSON::Builder::Escape#write<Slice(UInt8)>:Nil` |
| 5.1% | 2309 | `*Char::Reader#next_char:Char` |
| 4.49% | 2031 | `*Amber::Schema::CBOR@Amber::Schema::CBOR::write_json<IO::Memory, JSON::Any>:Nil` |
| 3.91% | 1767 | `*JSON::Lexer::StringBased#consume_string:String` |
| 3.22% | 1455 | `*IO+@IO#<<<Char>:IO+` |
| 2.79% | 1261 | `*String::Builder#increase_capacity_by<Int32>:(Pointer(UInt8) \| Nil)` |
| 2.06% | 932 | `*JSON::Lexer+@JSON::Lexer#next_token:JSON::Token` |
| 1.64% | 744 | `*JSON::Builder#start_scalar<Bool>:Nil` |
| 1.63% | 737 | `*Hash(String, JSON::Any)@Hash(K, V)#find_entry<String>:(Hash::Entry(String, JSON::Any) \| Nil)` |
| 1.53% | 693 | `*JSON::Builder#end_scalar<Bool>:(JSON::Builder::ArrayState \| JSON::Builder::DocumentEndState \| JSON::Builder::ObjectState)` |
| 1.45% | 654 | `*Amber::Schema::CBOR::Reader#read_json<Int32>:JSON::Any` |
| 1.42% | 644 | `*Float64@Float#to_json<JSON::Builder>:Nil` |
| 1.23% | 557 | `*JSON::Builder#string<String>:Nil` |
| 1.2% | 543 | `*Amber::Schema::CBOR::Reader#read_exact<Int32>:Slice(UInt8)` |
| 1.14% | 518 | `*String::new<Pointer(UInt8), Int32, Int32>:String` |
| 1.12% | 508 | `*JSON::Lexer+@JSON::Lexer#next_char:Char` |
| 1.1% | 500 | `*Hash(String, JSON::Any)@Hash(K, V)#[]=<String, JSON::Any>:JSON::Any` |
| 1.1% | 498 | `*IO::Memory#increase_capacity_by<Int32>:(Pointer(UInt8) \| Nil)` |
| 1.0% | 454 | `*Amber::Schema::CBOR::Reader#text_from<Slice(UInt8)>:String` |
| 0.97% | 437 | `*StringPool#get<Pointer(UInt8), Int32>:String` |
| 0.86% | 390 | `*IO::Memory#write<Slice(UInt8)>:Nil` |
| 0.85% | 385 | `*String#byte_slice<Int32, Int32>:String` |
| 0.85% | 383 | `*IO::Memory#write_byte<UInt8>:Nil` |
| 0.75% | 341 | `*JSON::PullParser#read_next:JSON::PullParser::Kind` |
| 0.73% | 331 | `*IO::Memory#read<Slice(UInt8)>:Int32` |
| 0.73% | 329 | `*String@Object#hash:UInt64` |
| 0.66% | 300 | `memset` |
| 0.66% | 299 | `(idle)` |
| 0.65% | 294 | `*IO+@IO#read_fully<Slice(UInt8)>:Int32` |
| 0.64% | 288 | `*JSON::Any#to_json<JSON::Builder>:Nil` |
| 0.62% | 279 | `*Amber::Schema::CBOR@Amber::Schema::CBOR::write_head<IO::Memory, UInt8, UInt64>:Nil` |
| 0.49% | 223 | `GC_allochblk_nth` |
| 0.49% | 221 | `*Int64@Int#to_json<JSON::Builder>:Nil` |
| 0.47% | 211 | `*Amber::Schema::CBOR::Reader#enforce_limit<Int32>:Nil` |
| 0.46% | 209 | `memcpy` |
| 0.46% | 207 | `*Amber::Benchmarks::Codec::PetSummaryPage@Object::from_json<String>:Amber::Benchmarks::Codec::PetSummaryPage` |
| 0.46% | 207 | `GC_malloc_kind` |
