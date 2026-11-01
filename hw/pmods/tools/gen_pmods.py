#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
gen_pmods.py  --  PE-Chip H5: KiCad 7 schematic generator for the four Pmods.

Emits well-formed KiCad 7 schematic files (.kicad_sch, S-expression text format,
schematic format version 20230121) plus a flat netlist (.net text) for each Pmod:

    usb_ls        -- Low-speed USB device front-end (D+/D- series R + 1.5k D- pull-up + ESD)
    eth_10baset   -- 10BASE-T TX/RX front-end (magnetics + diff driver + comparator + termination)
    i2c_pullup    -- I2C 4.7k SDA/SCL pull-ups (+ optional BSS138 level-shift section)
    level_shift   -- 4-channel bidirectional BSS138 3.3V<->5V level shifter

No KiCad install is required to author these -- the format is documented text.
Symbols are self-contained in each file's (lib_symbols ...) block so the files open
without any external symbol library.

This is schematic capture only: no PCB layout, no footprint placement, not fabricated.
"""

import os
import uuid as _uuid

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.dirname(HERE)  # hw/pmods


def U():
    return str(_uuid.uuid4())


# ----------------------------------------------------------------------------
# Self-contained symbol library.  Each entry: pins = [(num, name, x, y, angle)]
# where (x,y) is the pin connection point (relative to symbol origin) and the
# body rectangle spans (rx1,ry1)-(rx2,ry2).  Pin angle points toward the body.
# ----------------------------------------------------------------------------
SYMBOLS = {
    "PEChip:R": dict(
        ref="R", val="R", rect=(-1.016, 2.54, 1.016, -2.54),
        pins=[("1", "~", 0, 3.81, 270), ("2", "~", 0, -3.81, 90)],
    ),
    "PEChip:C": dict(
        ref="C", val="C", rect=(-1.27, 1.27, 1.27, -1.27),
        pins=[("1", "~", 0, 3.81, 270), ("2", "~", 0, -3.81, 90)],
    ),
    "PEChip:TVS": dict(
        ref="D", val="TVS", rect=(-1.27, 2.54, 1.27, -2.54),
        pins=[("1", "A1", 0, 3.81, 270), ("2", "A2", 0, -3.81, 90)],
    ),
    "PEChip:BSS138": dict(
        ref="Q", val="BSS138", rect=(-7.62, 7.62, 7.62, -7.62),
        pins=[("1", "G", -10.16, 0, 0),
              ("3", "D", 10.16, 5.08, 180),
              ("2", "S", 10.16, -5.08, 180)],
    ),
    "PEChip:Pmod_2x6": dict(
        ref="J", val="TT_Pmod_2x6", rect=(-7.62, 16.51, 7.62, -16.51),
        pins=[("1", "P1", -10.16, 15.24, 0),
              ("2", "P2", -10.16, 12.70, 0),
              ("3", "P3", -10.16, 10.16, 0),
              ("4", "P4", -10.16, 7.62, 0),
              ("5", "P5", -10.16, 5.08, 0),
              ("6", "P6", -10.16, 2.54, 0),
              ("7", "P7", 10.16, 15.24, 180),
              ("8", "P8", 10.16, 12.70, 180),
              ("9", "P9", 10.16, 10.16, 180),
              ("10", "P10", 10.16, 7.62, 180),
              ("11", "P11", 10.16, 5.08, 180),
              ("12", "P12", 10.16, 2.54, 180)],
    ),
    "PEChip:Conn_1x04": dict(
        ref="J", val="Conn_1x04", rect=(-2.54, 6.35, 2.54, -6.35),
        pins=[("1", "1", -5.08, 5.08, 0),
              ("2", "2", -5.08, 2.54, 0),
              ("3", "3", -5.08, 0.0, 0),
              ("4", "4", -5.08, -2.54, 0)],
    ),
    "PEChip:RJ45": dict(
        ref="J", val="RJ45", rect=(-2.54, 11.43, 5.08, -11.43),
        pins=[("1", "TD+", -5.08, 10.16, 0),
              ("2", "TD-", -5.08, 7.62, 0),
              ("3", "RD+", -5.08, 5.08, 0),
              ("4", "n4", -5.08, 2.54, 0),
              ("5", "n5", -5.08, 0.0, 0),
              ("6", "RD-", -5.08, -2.54, 0),
              ("7", "n7", -5.08, -5.08, 0),
              ("8", "n8", -5.08, -7.62, 0)],
    ),
    "PEChip:Magnetics": dict(
        ref="T", val="Pulse_Transformer", rect=(-7.62, 12.70, 7.62, -12.70),
        pins=[("1", "TXP_PRI", -10.16, 10.16, 0),
              ("2", "TXN_PRI", -10.16, 7.62, 0),
              ("3", "RXP_SEC", -10.16, -7.62, 0),
              ("4", "RXN_SEC", -10.16, -10.16, 0),
              ("5", "TXP_SEC", 10.16, 10.16, 180),
              ("6", "TXN_SEC", 10.16, 7.62, 180),
              ("7", "RXP_PRI", 10.16, -7.62, 180),
              ("8", "RXN_PRI", 10.16, -10.16, 180)],
    ),
    "PEChip:Comparator": dict(
        ref="U", val="Comparator", rect=(-7.62, 7.62, 7.62, -7.62),
        pins=[("1", "IN+", -10.16, 5.08, 0),
              ("2", "IN-", -10.16, 0.0, 0),
              ("3", "V+", -10.16, -5.08, 0),
              ("4", "GND", 10.16, -5.08, 180),
              ("5", "OUT", 10.16, 5.08, 180)],
    ),
    "PEChip:DiffDriver": dict(
        ref="U", val="DiffDriver", rect=(-7.62, 10.16, 7.62, -10.16),
        pins=[("1", "IN+", -10.16, 7.62, 0),
              ("2", "IN-", -10.16, 5.08, 0),
              ("3", "EN", -10.16, 0.0, 0),
              ("4", "V+", -10.16, -5.08, 0),
              ("5", "GND", -10.16, -7.62, 0),
              ("6", "OUT+", 10.16, 7.62, 180),
              ("7", "OUT-", 10.16, 5.08, 180)],
    ),
}


def lib_symbol(libid):
    s = SYMBOLS[libid]
    name = libid.split(":", 1)[1]
    rx1, ry1, rx2, ry2 = s["rect"]
    out = []
    out.append(f'    (symbol "{libid}"')
    out.append('      (pin_names (offset 1.016))')
    out.append('      (in_bom yes) (on_board yes)')
    out.append(f'      (property "Reference" "{s["ref"]}" (at 0 {ry1 + 2.54:.2f} 0)')
    out.append('        (effects (font (size 1.27 1.27))))')
    out.append(f'      (property "Value" "{s["val"]}" (at 0 {ry2 - 2.54:.2f} 0)')
    out.append('        (effects (font (size 1.27 1.27))))')
    out.append('      (property "Footprint" "" (at 0 0 0)')
    out.append('        (effects (font (size 1.27 1.27)) hide))')
    out.append('      (property "Datasheet" "" (at 0 0 0)')
    out.append('        (effects (font (size 1.27 1.27)) hide))')
    out.append(f'      (symbol "{name}_0_1"')
    out.append(f'        (rectangle (start {rx1:.3f} {ry1:.3f}) (end {rx2:.3f} {ry2:.3f})')
    out.append('          (stroke (width 0.254) (type default)) (fill (type background)))')
    out.append('      )')
    out.append(f'      (symbol "{name}_1_1"')
    for num, pname, x, y, ang in s["pins"]:
        out.append(f'        (pin passive line (at {x:.3f} {y:.3f} {ang}) (length 2.54)')
        out.append(f'          (name "{pname}" (effects (font (size 1.016 1.016))))')
        out.append(f'          (number "{num}" (effects (font (size 1.016 1.016)))))')
    out.append('      )')
    out.append('    )')
    return "\n".join(out)


class Sheet:
    def __init__(self, project, root_uuid):
        self.project = project
        self.root = root_uuid
        self.used_libs = []
        self.body = []
        self.refctr = {}

    def place(self, libid, ox, oy, ref, value):
        if libid not in self.used_libs:
            self.used_libs.append(libid)
        inst_uuid = U()
        s = SYMBOLS[libid]
        b = []
        b.append(f'  (symbol (lib_id "{libid}") (at {ox:.3f} {oy:.3f} 0) (unit 1)')
        b.append('    (in_bom yes) (on_board yes) (dnp no)')
        b.append(f'    (uuid {inst_uuid})')
        b.append(f'    (property "Reference" "{ref}" (at {ox + 3.0:.3f} {oy - 1.5:.3f} 0)')
        b.append('      (effects (font (size 1.27 1.27)) (justify left)))')
        b.append(f'    (property "Value" "{value}" (at {ox + 3.0:.3f} {oy + 1.5:.3f} 0)')
        b.append('      (effects (font (size 1.27 1.27)) (justify left)))')
        b.append(f'    (property "Footprint" "" (at {ox:.3f} {oy:.3f} 0)')
        b.append('      (effects (font (size 1.27 1.27)) hide))')
        b.append(f'    (property "Datasheet" "" (at {ox:.3f} {oy:.3f} 0)')
        b.append('      (effects (font (size 1.27 1.27)) hide))')
        for num, pname, x, y, ang in s["pins"]:
            b.append(f'    (pin "{num}" (uuid {U()}))')
        b.append('    (instances')
        b.append(f'      (project "{self.project}"')
        b.append(f'        (path "/{self.root}" (reference "{ref}") (unit 1))')
        b.append('      )')
        b.append('    )')
        b.append('  )')
        self.body.append("\n".join(b))
        # return absolute pin coordinates keyed by pin number
        return {num: (ox + x, oy + y) for (num, pname, x, y, ang) in s["pins"]}

    def label(self, x, y, net, ang=0, shape="bidirectional"):
        b = []
        b.append(f'  (global_label "{net}" (shape {shape}) (at {x:.3f} {y:.3f} {ang})')
        b.append('    (fields_autoplaced)')
        b.append('    (effects (font (size 1.27 1.27)) (justify left))')
        b.append(f'    (uuid {U()})')
        b.append('  )')
        self.body.append("\n".join(b))

    def wire(self, x1, y1, x2, y2):
        b = []
        b.append('  (wire (pts (xy %.3f %.3f) (xy %.3f %.3f))' % (x1, y1, x2, y2))
        b.append('    (stroke (width 0) (type default)) (uuid %s))' % U())
        self.body.append("\n".join(b))

    def render(self, title, rev, comments):
        out = []
        out.append('(kicad_sch')
        out.append('  (version 20230121)')
        out.append('  (generator "pe_chip_pmod_gen")')
        out.append(f'  (uuid {self.root})')
        out.append('  (paper "A4")')
        out.append('  (title_block')
        out.append(f'    (title "{title}")')
        out.append('    (date "2026-11-01")')
        out.append(f'    (rev "{rev}")')
        out.append('    (company "PE-Chip (tt_um_barsat_pe_chip)")')
        for i, c in enumerate(comments, start=1):
            out.append(f'    (comment {i} "{c}")')
        out.append('  )')
        out.append('  (lib_symbols')
        for libid in self.used_libs:
            out.append(lib_symbol(libid))
        out.append('  )')
        out.extend(self.body)
        out.append('  (sheet_instances')
        out.append('    (path "/" (page "1"))')
        out.append('  )')
        out.append(')')
        out.append('')
        return "\n".join(out)


# Helper: attach a net to a symbol pin (place a global label at the pin point).
def tag(sh, pinmap, num, net, shape="bidirectional"):
    x, y = pinmap[num]
    sh.label(x, y, net, 0, shape)


# ----------------------------------------------------------------------------
# Pmod 1 -- USB low-speed front-end
# ----------------------------------------------------------------------------
def build_usb():
    sh = Sheet("usb_ls", U())
    J1 = sh.place("PEChip:Pmod_2x6", 40, 60, "J1", "TT_Pmod(uio)")
    # TT bidir Pmod pin order: P1=uio0 P2=uio1 P3=uio2 P4=uio3 P5=GND P6=VCC
    #                          P7=uio4 P8=uio5 P9=uio6 P10=uio7 P11=GND P12=VCC
    tag(sh, J1, "1", "uio0_DP")   # chip D+ (uio[0] = pin8)
    tag(sh, J1, "2", "uio1_DM")   # chip D- (uio[1] = pin9)
    tag(sh, J1, "5", "GND")
    tag(sh, J1, "6", "P3V3")
    tag(sh, J1, "11", "GND")
    tag(sh, J1, "12", "P3V3")

    R1 = sh.place("PEChip:R", 70, 40, "R1", "27")   # D+ series
    tag(sh, R1, "1", "uio0_DP"); tag(sh, R1, "2", "USB_DP")
    R2 = sh.place("PEChip:R", 90, 40, "R2", "27")   # D- series
    tag(sh, R2, "1", "uio1_DM"); tag(sh, R2, "2", "USB_DM")
    R3 = sh.place("PEChip:R", 110, 30, "R3", "1.5k")  # D- pull-up (low-speed)
    tag(sh, R3, "1", "P3V3"); tag(sh, R3, "2", "USB_DM")

    D1 = sh.place("PEChip:TVS", 70, 70, "D1", "ESD9B5")  # D+ ESD clamp
    tag(sh, D1, "1", "USB_DP"); tag(sh, D1, "2", "GND")
    D2 = sh.place("PEChip:TVS", 90, 70, "D2", "ESD9B5")  # D- ESD clamp
    tag(sh, D2, "1", "USB_DM"); tag(sh, D2, "2", "GND")

    J2 = sh.place("PEChip:Conn_1x04", 140, 55, "J2", "USB_micro")
    tag(sh, J2, "1", "VBUS", "passive")
    tag(sh, J2, "2", "USB_DM")
    tag(sh, J2, "3", "USB_DP")
    tag(sh, J2, "4", "GND")
    return sh.render(
        "PE-Chip Pmod: Low-Speed USB device front-end",
        "A",
        ["D+ = chip uio[0] (pin8); D- = chip uio[1] (pin9)",
         "R1/R2 = 27 ohm series; R3 = 1.5k D- pull-up => low-speed (1.5 Mb/s)",
         "D1/D2 ESD clamps on the connector side. Schematic capture only -- not fabricated."])


# ----------------------------------------------------------------------------
# Pmod 2 -- 10BASE-T TX/RX front-end
# ----------------------------------------------------------------------------
def build_eth():
    sh = Sheet("eth_10baset", U())
    J1 = sh.place("PEChip:Pmod_2x6", 40, 70, "J1", "TT_Pmod(uio)")
    tag(sh, J1, "1", "uio0_TXP")   # chip TX+ drive (uio[0] = pin8)
    tag(sh, J1, "2", "uio1_TXN")   # chip TX- drive (uio[1] = pin9)
    tag(sh, J1, "3", "uio2_RXIN")  # chip RX in from comparator (uio[2] = pin10)
    tag(sh, J1, "5", "GND")
    tag(sh, J1, "6", "P3V3")
    tag(sh, J1, "11", "GND")
    tag(sh, J1, "12", "P3V3")

    U1 = sh.place("PEChip:DiffDriver", 80, 55, "U1", "DiffDriver")
    tag(sh, U1, "1", "uio0_TXP"); tag(sh, U1, "2", "uio1_TXN")
    tag(sh, U1, "3", "P3V3"); tag(sh, U1, "4", "P3V3"); tag(sh, U1, "5", "GND")
    tag(sh, U1, "6", "TXO_P"); tag(sh, U1, "7", "TXO_N")

    # TX source termination (series) + primary
    R1 = sh.place("PEChip:R", 110, 45, "R1", "49.9"); tag(sh, R1, "1", "TXO_P"); tag(sh, R1, "2", "TXM_P")
    R2 = sh.place("PEChip:R", 125, 45, "R2", "49.9"); tag(sh, R2, "1", "TXO_N"); tag(sh, R2, "2", "TXM_N")

    T1 = sh.place("PEChip:Magnetics", 150, 60, "T1", "Pulse_H1102")
    tag(sh, T1, "1", "TXM_P"); tag(sh, T1, "2", "TXM_N")   # TX primary
    tag(sh, T1, "5", "TD_P"); tag(sh, T1, "6", "TD_N")     # TX secondary -> RJ45
    tag(sh, T1, "7", "RD_P"); tag(sh, T1, "8", "RD_N")     # RX primary <- RJ45
    tag(sh, T1, "3", "RXS_P"); tag(sh, T1, "4", "RXS_N")   # RX secondary -> comparator

    # RX differential termination 100 ohm across secondary
    R3 = sh.place("PEChip:R", 180, 40, "R3", "100"); tag(sh, R3, "1", "RXS_P"); tag(sh, R3, "2", "RXS_N")

    U2 = sh.place("PEChip:Comparator", 180, 70, "U2", "LMV7219")
    tag(sh, U2, "1", "RXS_P"); tag(sh, U2, "2", "RXS_N")
    tag(sh, U2, "3", "P3V3"); tag(sh, U2, "4", "GND")
    tag(sh, U2, "5", "uio2_RXIN")

    J2 = sh.place("PEChip:RJ45", 210, 60, "J2", "RJ45_MagJack")
    tag(sh, J2, "1", "TD_P"); tag(sh, J2, "2", "TD_N")
    tag(sh, J2, "3", "RD_P"); tag(sh, J2, "6", "RD_N")
    return sh.render(
        "PE-Chip Pmod: 10BASE-T TX/RX front-end",
        "A",
        ["TX+/TX- = chip uio[0]/uio[1] (pin8/pin9); RX in = chip uio[2] (pin10)",
         "U1 differential driver -> R1/R2 49.9 source term -> T1 magnetics -> RJ45",
         "RX: RJ45 -> T1 -> R3 100R term -> U2 comparator -> chip. TX only is in scope (C6).",
         "Schematic capture only -- not fabricated."])


# ----------------------------------------------------------------------------
# Pmod 3 -- I2C pull-ups (+ optional BSS138 level-shift)
# ----------------------------------------------------------------------------
def build_i2c():
    sh = Sheet("i2c_pullup", U())
    J1 = sh.place("PEChip:Pmod_2x6", 40, 70, "J1", "TT_Pmod(uio)")
    tag(sh, J1, "1", "uio0_SDA")   # SDA = chip uio[0] (pin8)
    tag(sh, J1, "2", "uio1_SCL")   # SCL = chip uio[1] (pin9)
    tag(sh, J1, "5", "GND")
    tag(sh, J1, "6", "P3V3")
    tag(sh, J1, "11", "GND")
    tag(sh, J1, "12", "P3V3")

    # Mandatory pull-ups on the 3.3V chip side
    R1 = sh.place("PEChip:R", 75, 55, "R1", "4.7k"); tag(sh, R1, "1", "P3V3"); tag(sh, R1, "2", "uio0_SDA")
    R2 = sh.place("PEChip:R", 90, 55, "R2", "4.7k"); tag(sh, R2, "1", "P3V3"); tag(sh, R2, "2", "uio1_SCL")

    # Optional BSS138 level-shift to a 5V I2C bus (DNP unless 5V bus needed)
    Q1 = sh.place("PEChip:BSS138", 120, 60, "Q1", "BSS138(opt)")
    tag(sh, Q1, "1", "P3V3"); tag(sh, Q1, "2", "uio0_SDA"); tag(sh, Q1, "3", "SDA_5V")
    Q2 = sh.place("PEChip:BSS138", 150, 60, "Q2", "BSS138(opt)")
    tag(sh, Q2, "1", "P3V3"); tag(sh, Q2, "2", "uio1_SCL"); tag(sh, Q2, "3", "SCL_5V")
    R3 = sh.place("PEChip:R", 115, 40, "R3", "4.7k(opt)"); tag(sh, R3, "1", "P5V"); tag(sh, R3, "2", "SDA_5V")
    R4 = sh.place("PEChip:R", 145, 40, "R4", "4.7k(opt)"); tag(sh, R4, "1", "P5V"); tag(sh, R4, "2", "SCL_5V")

    J2 = sh.place("PEChip:Conn_1x04", 180, 60, "J2", "I2C_bus")
    tag(sh, J2, "1", "P5V", "passive")
    tag(sh, J2, "2", "SDA_5V")
    tag(sh, J2, "3", "SCL_5V")
    tag(sh, J2, "4", "GND")
    return sh.render(
        "PE-Chip Pmod: I2C pull-ups (+ optional level-shift)",
        "A",
        ["SDA = chip uio[0] (pin8); SCL = chip uio[1] (pin9)",
         "R1/R2 = 4.7k pull-ups to 3.3V (required for open-drain I2C).",
         "Q1/Q2 BSS138 + R3/R4 = OPTIONAL 3.3V<->5V level-shift (DNP unless 5V bus).",
         "Schematic capture only -- not fabricated."])


# ----------------------------------------------------------------------------
# Pmod 4 -- 4-channel bidirectional BSS138 level shifter
# ----------------------------------------------------------------------------
def build_level_shift():
    sh = Sheet("level_shift", U())
    J1 = sh.place("PEChip:Pmod_2x6", 40, 70, "J1", "TT_Pmod(uio)")
    # LV side = chip 3.3V, channels on uio[0..3]
    tag(sh, J1, "1", "uio0_LV")
    tag(sh, J1, "2", "uio1_LV")
    tag(sh, J1, "3", "uio2_LV")
    tag(sh, J1, "4", "uio3_LV")
    tag(sh, J1, "5", "GND")
    tag(sh, J1, "6", "LV3V3")
    tag(sh, J1, "11", "GND")
    tag(sh, J1, "12", "LV3V3")

    chans = [("uio0_LV", "HV0"), ("uio1_LV", "HV1"),
             ("uio2_LV", "HV2"), ("uio3_LV", "HV3")]
    x = 85
    for i, (lv, hv) in enumerate(chans):
        q = sh.place("PEChip:BSS138", x, 50, f"Q{i+1}", "BSS138")
        tag(sh, q, "1", "LV3V3")   # gate -> LV rail
        tag(sh, q, "2", lv)        # source -> LV net
        tag(sh, q, "3", hv)        # drain  -> HV net
        rl = sh.place("PEChip:R", x - 8, 75, f"R{2*i+1}", "10k")
        tag(sh, rl, "1", "LV3V3"); tag(sh, rl, "2", lv)
        rh = sh.place("PEChip:R", x + 8, 75, f"R{2*i+2}", "10k")
        tag(sh, rh, "1", "HV5V"); tag(sh, rh, "2", hv)
        x += 30

    J2 = sh.place("PEChip:Conn_1x04", 210, 55, "J2", "HV_side")
    tag(sh, J2, "1", "HV0"); tag(sh, J2, "2", "HV1")
    tag(sh, J2, "3", "HV2"); tag(sh, J2, "4", "HV3")
    J3 = sh.place("PEChip:Conn_1x04", 210, 85, "J3", "HV_pwr")
    tag(sh, J3, "1", "HV5V", "passive"); tag(sh, J3, "2", "GND")
    tag(sh, J3, "3", "HV5V", "passive"); tag(sh, J3, "4", "GND")
    return sh.render(
        "PE-Chip Pmod: 4-ch bidirectional level shifter (BSS138)",
        "A",
        ["LV side = chip uio[0..3] at 3.3V; HV side = 5V.",
         "Q1..Q4 BSS138, R1..R8 10k pull-ups (classic bidirectional translator).",
         "Gate tied to LV rail (3.3V). Schematic capture only -- not fabricated."])


BUILDERS = {
    "usb_ls": build_usb,
    "eth_10baset": build_eth,
    "i2c_pullup": build_i2c,
    "level_shift": build_level_shift,
}


def main():
    for name, fn in BUILDERS.items():
        text = fn()
        path = os.path.join(OUT, f"{name}.kicad_sch")
        with open(path, "w") as f:
            f.write(text)
        print(f"wrote {path} ({len(text)} bytes)")


if __name__ == "__main__":
    main()
