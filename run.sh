#!/bin/bash

clear

VULKAN=(/usr/local/src/vulkan/*)
VULKAN_SDK="${VULKAN[0]}/$(uname -m)"
echo $VULKAN_SDK
Name="Astro"

# -sanitize:address
odin_args="--collection:libs=libs -debug -define:GLFW_SHARED=false -keep-executable -out:$Name.bin -extra-linker-flags:\"-L$VULKAN_SDK/lib -Wl,-rpath,$VULKAN_SDK/lib\""
odin_command="run"
prefix=""


instruction="$prefix odin $odin_command src $odin_args"
echo "$instruction"
eval "$instruction"


