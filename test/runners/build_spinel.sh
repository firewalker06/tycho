#!/bin/sh
set -eu

destination=${1:?Usage: test/runners/build_spinel.sh DIRECTORY}
revision=3e3653a5520df0b620e9a779d116e83429ec662f
git -C "$destination" init --quiet
git -C "$destination" fetch --no-tags --depth=1 https://github.com/matz/spinel.git "$revision"
git -C "$destination" checkout --quiet --detach "$revision"
make -C "$destination" deps
make -C "$destination" -j4
