# Connect hard-macro power pins to the VPWR/VGND nets.
#
# LibreLane only makes these logical connections inside set_global_connections.tcl,
# gated on PDN_CONNECT_MACROS_TO_GRID == 1.  But that same flag also makes pdngen
# build a dedicated grid for each macro, which on a Tiny Tapeout tile comes out
# empty (single-layer PDN; pdngen trims its stripes around macros) and kills the
# flow with PDN-0233 before any later step can bridge the pins.
#
# So: turn the flag off, let ExtendPowerStripes draw the physical stripes over the
# macro's power columns, and do the logical hookup here instead.
import click
import odb
from reader import click_odb


# macro power pin name -> which tile net it belongs to
PIN_TO_NET = {
    "VDD!": "VPWR",
    "VDDARRAY!": "VPWR",
    "VSS!": "VGND",
    "VPWR": "VPWR",
    "VGND": "VGND",
}


@click.command()
@click_odb
def connect(reader):
    block = reader.block
    nets = {}
    for name in ("VPWR", "VGND"):
        n = block.findNet(name)
        if n is None:
            n = odb.dbNet_create(block, name)
            n.setSpecial()
            n.setSigType("POWER" if name == "VPWR" else "GROUND")
            print(f"[INFO] created net {name}")
        nets[name] = n

    total = 0
    for inst in block.getInsts():
        master = inst.getMaster()
        if not master.isBlock():          # hard macros only
            continue
        for iterm in inst.getITerms():
            sig = str(iterm.getSigType())
            if sig not in ("POWER", "GROUND"):
                continue
            pin = iterm.getMTerm().getName()
            net_name = PIN_TO_NET.get(pin, "VPWR" if sig == "POWER" else "VGND")
            if iterm.getNet() is not None:
                print(f"[INFO] {inst.getName()}/{pin} already on {iterm.getNet().getName()}")
                continue
            iterm.connect(nets[net_name])
            total += 1
            print(f"[INFO] connected {inst.getName()}/{pin} -> {net_name}")
    print(f"[INFO] macro power pins connected: {total}")


if __name__ == "__main__":
    connect()
