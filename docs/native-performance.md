# Profiling the compiled desktop app

Build on the Mac that will run the experiment. Keep the printed app path and its matching build report. The runner resolves its fixtures relative to the source directory, including when started from an extracted source ZIP. It requires Python 3.11+ and uses the standard library.

```bash
bash scripts/setup-macos.sh --build
# Set this to the exact relocated .app printed by the successful build.
app='/absolute/path/to/Oriel Browser.app'
binary="$app/Contents/MacOS/oriel-browser"
results=$(mktemp -d "${TMPDIR:-/tmp}/oriel-measure.XXXXXX")
chmod 700 "$results"
{
  sw_vers
  uname -m
  sysctl -n hw.model hw.memsize
  rustc -Vv
  xcodebuild -version
  pmset -g batt
  system_profiler SPDisplaysDataType
  shasum -a 256 "$binary"
  dwarfdump --uuid "$binary"
  otool -L "$binary"
  xcrun xctrace list templates
} >"$results/machine.txt" 2>&1
python3 scripts/performance_smoke.py --app "$app" --package --output "$results/package"
python3 scripts/performance_smoke.py --app "$app" --seconds 180 --output "$results/short"
python3 scripts/performance_smoke.py --app "$app" --seconds 7200 --output "$results/two-hours"
```

Record display scale and refresh rate, connected displays, power source, Low Power Mode, thermal conditions, Qt and Qt WebEngine versions from the build report, source revision/tree or archive manifest, and release binary SHA-256. A checkout SHA and its dirty flag describe the source directory inspected by the runner. For an archive, `sourceManifestVerified` records whether its listed files match in bytes and executable modes. When verification fails, `sourceManifestIntegrityReason` gives the reason and any well-formed IDs appear as `sourceManifestDeclaredCommit` and `sourceManifestDeclaredTree`. A missing manifest leaves the source identity unknown. The workload can still run after local edits. Pass `--build-report /absolute/path/to/the.build.json` to record the matching report digest and keep the report with the measurements. Use the build log/report to connect the executable to its source. Record equivalent metadata for each comparison. Keep other builds and workloads idle. Each invocation gets a fresh profile. Identify OS-cache-warm repeats separately from the first launch after boot.

The synthetic direct/embedded raw PDF matrix always runs. Pass `--pdfjs-dir /absolute/path/to/pdfjs-dist-5.4.624/package` for both external PDF.js cases. Verify the npm tarball SHA-256 `5c387457cd03cc2e7b9c9b1ed642e8148d1ba44c3b8e5b5b771526feb24b61b9` before extracting. The runner checks the PDF.js module and worker hashes. Pass `--model-fixtures /absolute/path/to/enpl` to exercise two local English-to-Polish translations, restore and cancellation. The three files must be named `<registry SHA-256>.bin` and match the production registry's size and digest. The runner waits for the real missing-model consent and navigation cancellation before provisioning the isolated model directory. With either fixture missing, the associated optional work is recorded as skipped. Supplying an incomplete fixture fails the run.

For a locally supplied document, add `--private-pdf /absolute/path/to/input.pdf --private-page 7`. The two loopback origins serve only the selected input and bounded fixture resources. Keep the entire output directory private. It contains actual-view .ppm captures to check against document-specific body text regions. Synthetic controls exclude headers, rules and bullets through registered page coordinates. On Linux the native top-level PDF viewer recommends Frozen and the production policy protects it from discard. The driver checks the refusal and pixels after wake. A discard-eligible document must pass actual discard, restoration, document identity and pixels. The per-case accelerated-lifecycle event records the path taken. Private document captures need their own independent oracle. No private file or derivative belongs in CI artifacts.

## Diagnosing a failed build gate

The build keeps its diagnostics when native verification fails. Start with
`rebuild/native/summary.json`: `reason` and `lastPhase` describe the workload
failure, while `cleanupError` separately records a failure stopping its processes.
A cleanup error always fails the gate, including after a successful workload; it
cannot replace an earlier failure. `native.log` includes both reasons when both
occur.

Translation checks require an explicit successful terminal outcome and at least
one applied segment in the nonempty fixture. An idle controller alone is not
success. A `translation-result` event records the terminal status, original
controller phase, bounded message, captured segment count and applied count.
The following DOM check still verifies real Polish text and exact restoration of
the original. Failed events also retain the controller outcome and, when relevant,
a bounded observation from the runner's own text fixture. Redirected and private
document content is excluded from that observation.

On macOS, group signalling can return `EPERM` when only unreaped zombies remain.
The runner accepts that case only after its direct child has exited and a bounded
check confirms group disappearance or no live group members. A live member,
failed process inspection or genuine permission denial still fails cleanup.
The normal group-wide TERM/KILL path also handles children that outlive the
browser parent.

## Separate Instruments trials

Run the following function once per template. Each invocation uses the same binary and a fresh isolated workload. A live process record appears on disk immediately after spawn. Attach after the same phase on each trial. The example samples the natural observation window. For startup, launch under an appropriate local startup template in a separate trial. Attaching after startup measures a different interval.

```bash
profile_trial() {
  local template="$1" trial="$2" worker pid
  python3 scripts/performance_smoke.py --app "$app" --seconds 180 --output "$results/$trial" &
  worker=$!
  while ! python3 - "$results/$trial/events.jsonl" <<'PY' 2>/dev/null
import json, sys
from pathlib import Path
lines = Path(sys.argv[1]).read_text().splitlines()
raise SystemExit(0 if any(json.loads(line).get("phase") == "soak-undisturbed" for line in lines) else 1)
PY
  do
    kill -0 "$worker" 2>/dev/null || { wait "$worker"; return 1; }
    sleep 1
  done
  pid=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$results/$trial/process.json")
  xcrun xctrace record --template "$template" --attach "$pid" --time-limit 30s \
    --output "$results/$trial.trace" || { wait "$worker"; return 1; }
  wait "$worker"
}
profile_trial 'Time Profiler' cpu
profile_trial 'Allocations' allocations
```

Use templates actually listed on the target machine. Local developer authorization may be required to attach to a signed process. Preserve the app's security settings. A stripped release executable can limit source attribution. For source-level analysis, retain the exact build's symbols and match UUIDs with `dwarfdump --uuid`. A symbol-rich rebuild is a distinct executable and needs its own recorded SHA and comparable run. The browser parent and WebEngine renderer processes have different stacks. Identify a renderer PID from the corresponding time-stamped sample when targeting renderer work.

The short Linux control uses 180 seconds, the sustained Linux observation uses 900 seconds, and a completed 7200-second Mac observation is two hours. Each interval excludes fixture setup and final cleanup. Runs include accelerated discard/restore controls, actual download-owner closure, warm-up, repeated loaded-tab cycles when time allows, matched quiet points and a final cleanup window. Sustained runs require the sentinel to naturally freeze and discard. Inspect `events.jsonl`, `samples.jsonl` and `summary.json` together. RSS sums include shared pages multiple times. Linux PSS is reported for a complete readable group, with readable-process counts otherwise. Renderer PIDs combine Qt’s native tab-renderer observations with OS renderer role labels inside that group. Some sandboxed processes retain their zygote command line. An unlabelled subframe or translation worker can therefore contribute to group totals without separate renderer attribution. CPU time from ps has one-second resolution per process on the Linux host tested. Cumulative CPU of currently live processes can drop when a renderer exits. A larger quiet plateau or retained renderer merits repeated matched observations. It alone establishes neither a leak nor energy usage.

For frame pacing or energy, use the matching target-supported Instruments template and report the exact device, workload, interval, display settings and process attribution. Collect frame intervals or an actual energy measurement before reporting either metric. Linux software-rendered timings and bridge command latencies cannot establish Mac frame or energy behavior.
