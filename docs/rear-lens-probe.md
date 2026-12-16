# Dual preview: verify 3× and 10× on the phone

The app uses its existing package and public Camera2 APIs. A zoom label in a
different app does not establish camera access here. This is a preview test:
no recording, JPEG capture, RAW stream or change to the thermal pipeline.

## Quick test / 真机操作

1. Use a bright distant subject with fine details. Start the thermal feed,
   enable **Dual camera**, and keep the initial 1× view moving for at least
   two seconds. The app uses the main camera as its reference.
2. Open **ⓘ → Test lens 3×**. Pan slowly for 10–15 seconds. Read the label
   beside the zoom buttons. Tap **1×** and check both images keep updating.
3. Repeat for **Test lens 10×**. A disabled row means no usable route is
   known at that time. If a trial stalls, check the fallback and try the
   lower preview size using **ⓘ → Try 480p / 15**.
4. Before closing Dual mode, use **ⓘ → Copy diagnostics**. Record the One UI
   version separately. The report includes model, build, SDK, IDs, sizes and
   capture data; check it before sharing. No images are included.

中文：在光线充足处对准远景。保持热成像工作，开启双摄寻鸟，在 1× 等至少 2 秒。
点 **ⓘ → 测试镜头 3×**，缓慢移动手机 10–15 秒，记下倍率旁的状态。
切回 1×，确认热成像和可见光画面都在更新。再用 10× 重复一次。
关闭双摄前点 **ⓘ → 复制诊断**，另记 One UI 版本。无需录像。

## How to read a result

| Label | Evidence |
| --- | --- |
| Physical / 物理 | Two consecutive advancing capture **and** texture samples identify the chosen camera and its advertised focal length. For a logical child, only the result keyed by that child counts. |
| Auto / 自动 | The system selected the matching active physical ID and focal length on a logical zoom request. This does not lock the lens. |
| Digital / 数字 | A crop path was requested, or the observed main camera remained active at the higher zoom. |
| Unverified / 未验证 | No reliable match yet. A working preview or matching zoom ratio alone is insufficient. |
| Unavailable / 不可用 | No eligible route or the preview failed. Check both the last result and the failure reason. |

If metadata is missing, briefly cover **one rear lens at a time** without
moving the phone. Compare with 1×, uncover and repeat. Note which lens
blocks the visible image and whether the system switches away. Report this
separately; a manual check does not enable a lens automatically.

| Requested | Label | Opened / bound / active IDs | mm / boundMm | Size | 10–15 s live? | Back to 1× with thermal live? |
| --- | --- | --- | --- | --- | --- | --- |
| 3× | | | | | | |
| 10× | | | | | | |

## Implementation limits

- The inventory comes from the public rear camera list and each logical
  camera's advertised physical IDs. Trials use an advertised 4:3 or 16:9
  SurfaceTexture size. A standalone camera is opened directly; a child
  is attached to its parent via an output configuration.
- Focal length divided by sensor diagonal estimates the field of view
  relative to 1×. A ±18% window shortlists candidates; the measured focal
  length must match the candidate within 3%. These are heuristics, not a
  measurement of precise optical magnification or ring calibration.
- The trial requests the chosen module at its own 1×. A verified route is
  reused only within this Dual session. The latest per-tier evidence appears
  above the rolling history. An unsupported pin falls back to the original
  camera's zoom if supported, otherwise 1×. If the same module is also
  advertised as a logical child, that route may be tried first.
- A new Dual session resets verification. Manual camera-ID selection remains
  a separate diagnostic mode; use **Return to 1×** to restart the default view.

Android references: [multi-camera](https://developer.android.com/media/camera/camera2/multi-camera),
[active physical ID](https://developer.android.com/reference/android/hardware/camera2/CaptureResult#LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID).
