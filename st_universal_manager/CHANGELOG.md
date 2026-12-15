## 0.2.3
- Pin the driver builder to the MQTT event-wakeup revision. Queued sensor, state and button reports can wake the existing MQTT worker on supported hubs rather than waiting for an idle read timeout. Keep the existing read loop as a fallback if local wakeup sockets are unavailable.
- Retain all supported sensor profiles while compacting the largest package. No changes to MQTT topics, package keys, credentials or device assignments.
- Updating the add-on alone does not deploy drivers. Check existing drivers, run the preflight build and update the selected existing families in the manager. Verify one family on the physical hub before rolling out the others.

## 0.2.1
- Stability-only shared MQTT update: independent five-second watchdog for SDK and wonjj lifecycle drivers, cancellation/close after 40 seconds without worker progress, and restart once the prior worker exits. No duplicate session is started while the old worker remains active.
- Age-ordered coalescing queue with offline priority and fresh button-event quota, at most four queued transmissions per iteration; drop button events delayed more than five seconds. Use a positive 200 ms socket read timeout.
- Isolate cache reads and state synchronization failures to the affected device, retry on the next snapshot, and flag a queued snapshot overdue after 45 seconds. This is bridge availability, not proof of physical Zigbee health.
- Preserve OAuth, MQTT settings, device/driver identities and all existing controls. Constrain ZCL Sensors package size using whitespace-only compaction of reviewed own Lua modules.
- Mock runtime tests and build verification do not replace physical hub testing; deploy one family at a time, and verify its heartbeat and state reports.

## 0.2.0
- Add Samsung account OAuth as the default authentication method using pinned official CLI PKCE, refresh and credential storage; preserve optional temporary PAT fallback.
- Headless HA ingress login: open official Samsung URL on the phone, then paste the matching localhost callback URL only into the same admin session. No public callback port or password collection.
- Store the CLI OAuth home under /data/oauth-cli (private permissions; backups may contain tokens); do not persist CLI logs. Local credential deletion and login cancellation available.
- Preserve package keys, device identities, MQTT configuration, and existing update checks. Keep 0.1.9 runtime fixes. Live Samsung authentication and Edge deployment require user verification.

## 0.1.9
- Pace initial device availability and MQTT sends; back off repeated short-lived connections and restart a failed SDK worker even with unchanged settings.
- Handle confirmed partial TCP writes with bounded retries and log sanitized disconnect reasons. Preserve existing family, MQTT topics, discovery unique IDs and relay commands.
- Regression tests cover eight-switch startup, reconnect, fatal worker failure and partial writes. Switch-family deployment and physical-hub verification still required.

## 0.1.8
- Add TS011F Power Restore preference to power-metering switch profiles; writes only for TS011F / _TZ3000_5f43h46b on the official Zigbee Switch overlay. Default unchanged; off/on/restore map to Tuya OnOff 0x8002 Enum8 values 0/1/2.
- No immediate relay command, periodic restore writes, or changes to MQTT discovery identities; keep existing power polling. Persist last submitted choice, not verified device state. Other models ignore the preference.
- Pin the add-on builder to the new overlay revision; regression tests cover explicit changes, restart and unrelated models. Real device power-cycle verification required.

## 0.1.7
- Persist the last validated hub/channel UUID pair in the add-on data directory; prefill it after restart and update.
- Save only after successful inventory/plan validation; rejected target changes retain the previous pair. No personal IDs or PAT in source.
- Add persistence, restart-prefill and target-change regression tests.

## 0.1.6
- Add opt-in `zcl-controls` package selection for original wonjj6768 ZCL Controls remotes and multi-component buttons. Keep the existing seven packages selected by default.
- Use the existing pinned upstream builder and MQTT button-event bridge; first installation requires explicit new-package approval and manual compatible driver selection in SmartThings.
- Add inventory and UI selection regression tests. Physical hub and MQTT button-event verification still required.

## 0.1.5
- Add manual Radar query all DP button for the two HOBEIAN TS0601 fingerprints in ef00-presence-general-2. Send one EF00 0x03 read request, with per-device 30-second cooldown; no polling.
- Accumulate observed DP values and last query/report timestamps in Radar DP report attributes. No unverified distance inference.
- Scope additional code to the presence package to preserve Samsung package size limits for unrelated drivers.
- Physical query response and measured-distance availability remain unverified.

## 0.1.4
- Add read-only EF00 radar DP diagnostics for TS0601 / _TZE200_rhgsbacq and _TZE200_y8jijhba in the supported Edge driver.
- Publish the latest received DP report in HA MQTT Discovery and Edge logs, marking undocumented DP IDs. No estimated distance, additional Zigbee polling or SmartThings capability changes.
- Pin the add-on driver builder to the tested radar diagnostics merge revision. Physical hub validation remains required.

## 0.1.3
- Poll active power every 10 seconds for the TS011F / _TZ3000_5f43h46b variant on the official Zigbee switch driver, without changing relay state.
- Accept lux/LUX illuminance units and expand sensor zero-value and polling regression coverage.

## 0.1.2
- Forward capability reports immediately through the SmartThings device extension API.

## 0.1.1
- Discover SmartThings child switches as individual MQTT devices and retry interrupted discovery.

## 0.1.0
- Ingress web UI; temporary PAT authentication
- Existing seven driver inventory, dry run, and identity-checked deployment
- Optional per-build common MQTT settings with explicit consent
