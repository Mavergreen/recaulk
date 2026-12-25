# Where electron/runtime came from

`host/` and `js/` began as byte copies of `electron/upstream/runtime/host` and `electron/upstream/runtime/js`:
Electron-Converter at `UPSTREAM_COMMIT`, under `electron/upstream/LICENSE`. Changes are made here; `electron/upstream`
is never edited.

`COPY_COMMIT` is the commit of this repository that made the copy and changed neither tree. `HOST_SHA256` and
`JS_SHA256` are what `sh build/vendored-tree-hash.sh DIR` prints for each tree as copied.
`tests/electron/runtime-copy.sh` checks these lines.

```
UPSTREAM_COMMIT=50646792971a554743669c2276d9c23ee8758b52
COPY_COMMIT=c4867fdead9187685bd590f9a6e19ef0190c8381
HOST_SHA256=e26c6948cf0e3068c3488fc95310248b529fb014a46c8bfe97e59684535c93c5
JS_SHA256=d179a3efde22b26689f29519d70ffda675b95dcdf29aa0b2a386eea7b161e963
```
