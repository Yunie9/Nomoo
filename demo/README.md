# Observation log · Night 07

English · [简体中文](../docs/zh-CN/demo/README.md)

We photographed **3 targets** over **108 frames** tonight. Open the [observing dashboard](night.html) and compare the exposure times with the [raw data](observations.json).

> This fictional observing log is an offline Nomoo demo. The dashboard is a static snapshot. Both scripts read the same JSON file.

## Tonight’s observations

| Start | Target | Frames | Per frame | Total exposure |
| --- | --- | ---: | ---: | ---: |
| 20:15 | M31 Andromeda Galaxy | 24 | 60 s | 24 min |
| 21:40 | M45 Pleiades | 36 | 30 s | 18 min |
| 23:10 | M42 Orion Nebula | 48 | 45 s | 36 min |

### Which target had the longest exposure?

The Orion Nebula accounted for **36 minutes**, almost half the total. We only count time with the shutter open. Focusing and waiting are excluded.

## Check the data

Run either command from the project root. The Python version also prints clickable file paths.

```bash
python3 demo/report.py
swift demo/Exposure.swift
```

### Cross-check the two implementations

- [Python · Calculate exposure for one target](report.py#L8)
- [Swift · Read the observations](Exposure.swift#L15)
- [Python · Print each result](report.py#L16)

The two Python references should jump to different lines in the same Tab. Expect a total exposure of **78 minutes**.

## Handoff checklist

- [x] Export all three sets of observations
- [x] Generate a static dashboard
- [ ] Add to the [observing notes](observing-notes.txt)
- [ ] Choose the first target for tomorrow night

## Try it in Nomoo

1. Run the Python script in a terminal. Hold ⌘ and click a path in its output to open the file on the right.
2. In this document, press ⇧⌘O to jump to “Check the data”. Hold ⌘ and click each Python reference in turn.
3. Open the dashboard and click Edit. In the header, change “Night 07” to “Night 08”. Press ⇧⌘M to preview the draft, then switch back and undo the edit.
4. Open the observing notes, add a line and save with ⌘S. Then ⇧⌘-click the notes path in the terminal to open it in an external app.
