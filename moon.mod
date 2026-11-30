// Learn more about moon.mod configuration:
// https://docs.moonbitlang.com/en/latest/toolchain/moon/module.html
//
// To add a dependency, run this command in your terminal:
//   moon add moonbitlang/x
//
// Or manually declare it in `import`, for example:
// import {
//   "moonbitlang/x@0.4.6",
// }

name = "SundayT1998/chroma-client"

version = "0.1.17"

readme = "README.mbt.md"

repository = "https://github.com/SundayT1998/moonbit-language-chroma-client"

license = "Apache-2.0"

keywords = [ "chroma", "vector-database", "embedding", "rag", "http-client" ]

preferred_target = "wasm"

description = "A Chroma vector database HTTP client for MoonBit: collections, records, queries and embeddings."

import {
  "moonbitlang/async@0.22.11",
}
