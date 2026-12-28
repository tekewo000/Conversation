# PC semantic recall

Run the following from the repository root on Windows x64. The setup script
verifies the sizes and SHA-256 hashes of both model files and the CPU runtime.
It reuses valid files that are already present.

```powershell
./scripts/setup-pc-rag.ps1
./scripts/setup-pc-storage.ps1
$env:CONVERSATION_RAG_TEST_ASSETS = (Resolve-Path .tools/rag).Path
./.tools/odin/dist/odin.exe test daemon/rag -vet -strict-style -o:speed -define:ODIN_TEST_THREADS=1 -define:CONVERSATION_PC_CIPHER=true
```

The daemon uses the directory passed through `--assets DIR`, or the `assets`
directory next to the executable. It loads `ruri-q8.onnx`, `tokenizer.model`,
and `onnxruntime.dll` from there. SentencePiece Unigram tokenization runs directly in Odin
for the pinned Ruri vocabulary and identity normalizer. The tests compare
token IDs to SentencePiece 0.2.1, including whitespace, Unicode byte fallback,
and truncation. [SentencePiece](https://github.com/google/sentencepiece/tree/v0.2.1)

The model uses the same query and document prefixes as Android, mean pooling,
and L2 normalization over 256 dimensions. Both inputs have a 256-token limit
including boundary tokens. Long memories can therefore lose recall for details
near the end. The local scan returns up to 24 records with cosine similarity
of at least 0.65. This follows Android's cutoff. The cutoff admits some unrelated
items in the synthetic fixture, and the test verifies that the paraphrase ranks
ahead of them. [Ruri v3](https://huggingface.co/cl-nagoya/ruri-v3-30m)

The index lives in daemon memory and rebuilds for each profile session. On the
indexing thread, copy one batch under the database lock with `read_batch`, then
use `apply_batch` outside that lock. A successful batch commits its vectors,
supersession removals, and cursor together. The core applies its lexical and
source checks to the returned IDs. Missing assets, inference failures and a
cold or empty index leave the core's lexical recall available.

The tests use a temporary conversation database and synthetic records. They
exercise the native model, ranking, source-grounded retrieval, incremental
updates, and an exact scan over 100,000 vectors. They print model initialization
time and warm latency percentiles on the test machine.
