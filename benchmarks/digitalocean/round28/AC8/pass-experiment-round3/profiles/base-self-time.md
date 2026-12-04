base: 47282 samples at 200 µs

| self share | samples | function |
|---:|---:|---|
| 13.23% | 6257 | `(http://127.0.0.1:53594/codec_bench_worker.js)` |
| 11.65% | 5507 | `listOfOperations` |
| 8.09% | 3825 | `*JSON::Builder::Escape#write<Slice(UInt8)>:Nil` |
| 7.1% | 3355 | `*IO+@IO#<<<Char>:IO+` |
| 6.47% | 3057 | `GC_mark_from` |
| 5.1% | 2410 | `*JSON::Lexer::StringBased#consume_string:String` |
| 4.87% | 2304 | `*Amber::Schema::CBOR@Amber::Schema::CBOR::write_json<IO::Memory, JSON::Any>:Nil` |
| 3.12% | 1474 | `*Char::Reader#next_char:Char` |
| 2.58% | 1221 | `*String::Builder#increase_capacity_by<Int32>:(Pointer(UInt8) \| Nil)` |
| 2.34% | 1106 | `*JSON::Lexer+@JSON::Lexer#next_token:JSON::Token` |
| 1.99% | 941 | `*JSON::Builder#string<String>:Nil` |
| 1.87% | 885 | `*Amber::Schema::CBOR::Reader#read_json<Int32>:JSON::Any` |
| 1.51% | 715 | `*Amber::Schema::CBOR::Reader#read_exact<Int32>:Slice(UInt8)` |
| 1.48% | 699 | `*JSON::PullParser#read_next:JSON::PullParser::Kind` |
| 1.46% | 692 | `*JSON::Builder#start_scalar<Bool>:Nil` |
| 1.15% | 544 | `*IO::Memory#write<Slice(UInt8)>:Nil` |
| 1.12% | 531 | `*Float64@Float#to_json<JSON::Builder>:Nil` |
| 1.12% | 528 | `*Amber::Schema::CBOR@Amber::Schema::CBOR::write_head<IO::Memory, UInt8, UInt64>:Nil` |
| 0.98% | 461 | `*JSON::Lexer+@JSON::Lexer#next_char:Char` |
| 0.94% | 444 | `*JSON::Builder#end_scalar<Bool>:(JSON::Builder::ArrayState \| JSON::Builder::DocumentEndState \| JSON::Builder::ObjectState)` |
| 0.89% | 423 | `*IO::Memory#increase_capacity_by<Int32>:(Pointer(UInt8) \| Nil)` |
| 0.89% | 422 | `*Hash(String, JSON::Any)@Hash(K, V)#find_entry<String>:(Hash::Entry(String, JSON::Any) \| Nil)` |
| 0.87% | 409 | `*Amber::Schema::CBOR::Reader#text_from<Slice(UInt8)>:String` |
| 0.83% | 392 | `*StringPool#get<Pointer(UInt8), Int32>:String` |
| 0.81% | 382 | `*Hash(String, JSON::Any)@Hash(K, V)#[]=<String, JSON::Any>:JSON::Any` |
| 0.75% | 355 | `*IO::Memory#write_byte<UInt8>:Nil` |
| 0.75% | 353 | `GC_allochblk_nth` |
| 0.7% | 333 | `GC_malloc_kind` |
| 0.64% | 301 | `*IO+@IO#read_fully<Slice(UInt8)>:Int32` |
| 0.63% | 296 | `*String#byte_slice<Int32, Int32>:String` |
| 0.59% | 279 | `*String::new<Pointer(UInt8), Int32, Int32>:String` |
| 0.51% | 241 | `*Amber::Schema::CBOR::Reader#read_byte:UInt8` |
| 0.49% | 230 | `*JSON::Any#to_json<JSON::Builder>:Nil` |
| 0.44% | 210 | `*Int64@Int#to_json<JSON::Builder>:Nil` |
| 0.42% | 197 | `*JSON::Parser#parse_object:JSON::Any` |
| 0.4% | 188 | `*JSON::Lexer+@JSON::Lexer#consume_number:String` |
| 0.39% | 184 | `*IO::Memory#read<Slice(UInt8)>:Int32` |
| 0.38% | 180 | `GC_realloc` |
| 0.38% | 178 | `*Amber::Benchmarks::Codec::PetSummaryPage@Object::from_json<String>:Amber::Benchmarks::Codec::PetSummaryPage` |
| 0.37% | 176 | `(garbage collector)` |
