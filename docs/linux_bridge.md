# Linux bring-up over USB / Ethernet — bridge plan (checklist H3 / H4)

Status: **architecture + the on-chip halves are ready; the live step needs a Linux
host (USB/IP, TAP) that this macOS sim environment does not have.** This records the
exact plan so H3/H4 are one Linux session from running, and states honestly why they
are not green.

## What already exists (the chip side, in sim)
- **USB low-speed device** (`test/usb_ls`, C5): NRZI, bit-stuffing, CRC5/16, SYNC/PID/
  EOP, D+/D- J/K/SE0, and a GET_DESCRIPTOR enumeration that round-trips against an
  independent host model.
- **10BASE-T** (`test/eth_10baset`, C6): Manchester, CRC32, preamble/SFD, edge-timestamp
  clock recovery, and an ARP request→reply exchange.
- **Pmods** (`hw/pmods`, H5): USB-LS (series R + 1.5 kΩ pull-up) and 10BASE-T
  (driver + magnetics + comparator) schematics.

## H3 — `lsusb` / keystrokes (USB/IP bridge)
1. Verilate the SoC (the `host/vbridge.cpp` bridge already exposes set-inputs → step-
   clock → get-outputs over stdio) and load the USB-device firmware.
2. A user-space shim speaks the **usbip** protocol to the Linux kernel's `vhci-hcd`
   and translates each URB into wire-level D+/D- transitions fed to the Verilated chip,
   reading its replies back. `modprobe vhci-hcd; usbip attach` binds it as a virtual
   device.
3. Success = `lsusb` shows the device and a HID report delivers keystrokes.
- **Known risk (the hard part):** simulation speed vs. the kernel's enumeration
  timeouts. Low-speed USB is 1.5 Mbit/s; the Verilated SoC must service the SETUP/
  turnaround windows faster than the kernel's control-transfer timeout, or enumeration
  fails. Mitigations: run the bridge with the sim free-running (no real-time pacing),
  raise `CONFIG_USB_…` timeouts, or stub the SOF timing. This is why it is scoped to a
  real Linux session, not asserted here.

## H4 — `ping` / ARP (TAP bridge)
1. Verilate the SoC with the 10BASE-T firmware (on the 100 MHz model C6 needs).
2. A shim bridges the chip's TD±/RD± Manchester pins to a Linux **TAP** interface:
   decode the chip's TX to Ethernet frames → write to the TAP; read TAP frames →
   Manchester-encode onto the chip's RX pins. `ip tuntap add; ip addr add`.
3. Success = `arping`/`ping` to the chip's IP gets replies (the ARP/ICMP logic is the
   C6 exchange, extended to ICMP echo).

## Honest scope
The chip-side protocol logic is done and independently decoded in sim; the Pmod
schematics exist. What is **not** done and needs a Linux host + root: the usbip/TAP
kernel bridges and the real-time/timeout reconciliation. On this macOS environment
there is no Linux kernel to attach to, so H3/H4 remain open with this plan as the
hand-off. (These are the "requires other team / hardware" items the goal excludes.)
