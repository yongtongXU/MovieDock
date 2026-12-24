#!/bin/zsh
set -eu
cd "${0:A:h}"
exec ./Native/build.zsh release
