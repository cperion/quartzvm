#!/bin/bash
# C embedding test: tests/embed/c_embed_host.c hosts Quartz through src/quartz.h and calls the API that
# tests/embed/c_embed_lib.qz exports (the value of its top level). Builds the host, then runs it.
cd "$(dirname "$0")/../.."
make -j --no-print-directory test-embed
