"""
LibreLane plugin: logically connect hard-macro power pins to VPWR/VGND.

See odb_connect_macro_power.py for why this is needed. Inserted via
src/config.json:

    "meta": { "substituting_steps": {
        "+OpenROAD.GeneratePDN": "Project.ExtendPowerStripes",
        "+Project.ExtendPowerStripes": "Project.ConnectMacroPower" } }
"""
import os

from librelane.steps import Step
from librelane.steps.odb import OdbpyStep

HERE = os.path.dirname(os.path.abspath(__file__))


@Step.factory.register()
class ConnectMacroPower(OdbpyStep):
    id = "Project.ConnectMacroPower"
    name = "Connect Macro Power Pins"

    def get_script_path(self):
        return os.path.join(HERE, "odb_connect_macro_power.py")
