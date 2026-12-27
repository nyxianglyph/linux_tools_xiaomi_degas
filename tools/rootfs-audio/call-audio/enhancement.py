# SPDX-License-Identifier: GPL-2.0-only
"""Hand the echo and noise control parameters to MD1."""
import logging
import mmap
import struct
from pathlib import Path

EARPIECE, SPEAKER = 'earpiece', 'speaker'
FILES = Path('/run/degas-speech-params')  # written by degas-speech-params
# sph_usip_shm_t of the stock audio HAL
GUARD = b'\x0a' * 32
HEADER, PARAMETERS, SIZE = 0xc00, 0x4000, 0x30000


def load(memory):
    """Fill the shared memory. Return the size and index of each output's set."""
    if memory is None:
        return {}
    try:
        sets = {name: (FILES / f'{name}.bin').read_bytes() for name in (EARPIECE, SPEAKER)}
    except FileNotFoundError as error:
        logging.warning('no speech parameters, echo is not cancelled: %s', error)
        return {}

    with mmap.mmap(memory, SIZE) as shared, memoryview(shared) as raw, raw.cast('I') as words:
        def write(offset, data):
            # Device memory only takes aligned accesses, so no slices.
            for i, word in enumerate(struct.unpack(f'<{len(data) // 4}I', data), offset // 4):
                words[i] = word

        write(HEADER, GUARD + struct.pack('<II', HEADER + 0x28, PARAMETERS))
        write(SIZE - len(GUARD), GUARD)
        places, index = {}, 0
        for name, data in sets.items():
            write(PARAMETERS + index, data)
            places[name] = (len(data), index)
            index += len(data)
    return places
