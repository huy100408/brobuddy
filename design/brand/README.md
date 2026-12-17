# BroBuddy brand assets

The mascot is a chibi character split vertically into a beige half and a white half, wearing navy over-ear headphones, with rosy cheeks.

| File | Use |
|---|---|
| `brobuddy-pose-sheet.png` | Source sticker sheet (1024×768). Nine poses. |
| `brobuddy-turnaround-icon.png` | Source turnaround (front, left, back, right views) and desktop icon (1344×756). |
| `poses/*.png` | Transparent cut-outs of the nine poses (about 140–220 px tall). |
| `brobuddy-icon-square.png` | Opaque square icon for iOS and the App Store. 286 px is a placeholder until a 1024 px export arrives. |
| `brobuddy-icon-macos.png` | The same art with a rounded-rect alpha mask (22.37% radius) for the macOS icon. |

## Pose → app state

| App state | Pose file |
|---|---|
| idle / greeting | `normal` |
| thinking (waiting on the model) | `coffee` |
| acting: typing, clicking, running tools | `typing` |
| reading files, code or the screen | `working` |
| asleep / idle timeout (animation paused, about 0% CPU) | `sleeping` |
| error / tool failure | `angry` |
| task failed / denied | `sad` |
| task finished | `success` |
| long task / rate-limited | `tired` |
| drawing on screen (`artist`) | `normal` plus a code-drawn stylus overlay (no source art yet) |
| blocked prompt injection (`shield`) | `normal` plus a code-drawn shield overlay (no source art yet) |

The cut-outs come from the source sheets: background reachable from the image border is removed by flood fill, and `normal` and `sleeping` use outline closing because their white half touches the background. Regenerate them from higher-resolution sources when those exist.
