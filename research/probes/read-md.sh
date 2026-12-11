#!/bin/bash
# Reads the LG's HDMI Dolby metadata register block (0xcc8c0200, 512 bytes; safe). NEVER read 0xc9006000: it reboots the TV.
ssh -o LogLevel=ERROR ${TV_SSH:?set TV_SSH to the TV ssh target} 'i=0; while [ $i -lt 128 ]; do printf "%08x " $(devmem $((0xcc8c0200 + i*4)) 32); i=$((i+1)); [ $((i%8)) -eq 0 ] && echo; done'
