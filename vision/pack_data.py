"""python pack_data.py OUT_DIR DIR [DIR ...]: capture folders -> one packed training set."""
import sys
from camnet.data import pack
pack(sys.argv[2:], sys.argv[1])
