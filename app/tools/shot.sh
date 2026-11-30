#!/bin/bash
# 只截 Roomy 自己的窗口（不管它在不在前台），不碰别的窗口。
#   tools/shot.sh /tmp/out.png
OUT="${1:-/tmp/roomy-window.png}"
WID=$(swift - <<'SWIFT' 2>/dev/null
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
for w in list where (w["kCGWindowOwnerName"] as? String) == "Roomy" && (w["kCGWindowLayer"] as? Int) == 0 {
    if let b = w["kCGWindowBounds"] as? [String: Any], (b["Width"] as? Double ?? 0) > 400 {
        print(w["kCGWindowNumber"] as! Int); break
    }
}
SWIFT
)
[ -n "$WID" ] || { echo "✗ 没找到 Roomy 窗口"; exit 1; }
screencapture -x -o -l "$WID" "$OUT" && echo "✓ $OUT (window $WID)"
