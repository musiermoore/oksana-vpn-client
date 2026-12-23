# System VPN quick actions

- **Windows:** the Oksana VPN icon appears in the notification area while the app runs (it may be inside the hidden icons). Right click opens status, connect/disconnect and open-window actions. Closing the app still exits normally; minimizing leaves the tray action available.
- **macOS:** the menu-bar shield shows connection status, connect/disconnect and open-window actions. Closing the application still has its original behavior.
- **Android:** edit the system Quick Settings panel and add **Oksana VPN**. Tapping the active tile stops the service directly. On a disconnected tile, if the client has a usable selection, the tile returns to the app and connects that selection; otherwise it only opens the app so the user can choose a profile. No automatic selection is silently initiated on cold launch. The tile does not store a subscription, server, or credentials.

Native connect actions are unavailable while there is no usable selection or the runtime is starting/stopping. The Flutter controller checks eligibility again when receiving a native action. An explicit tile disconnect is reported as user-initiated to prevent automatic recovery from reconnecting against the user's choice. The Android exported activity accepts only short-lived single-use action tokens minted inside its own process by the tile.

Manual device verification (not needed for the Dart unit tests):

1. Start the new client build and choose a working profile. Confirm the system icon/tile status agrees with the main screen.
2. Minimize the desktop app. Open the tray/menu-bar action, connect, then disconnect. Confirm status updates, and open the window from the same menu.
3. On Android, add the tile. Connect from the selected profile, turn VPN off directly from the Quick Settings tile, and verify it stays off even if auto-recovery is enabled. Reopen/launch the client from the inactive tile with no selection and confirm no surprise connection occurs.
4. Check normal app close/logout behavior and ensure system actions cannot reconnect while the app is switching profiles or before the necessary settings and permissions are loaded.
