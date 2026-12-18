# The recursive-agent demo's sandbox image: moca's remote-worker base
# (bash, git, Python 3 — what the deployment's own default template builds
# from) plus the three things this demo's inner level needs in sandbox A:
# Node 22, mocactl, and Pi, the coding agent that thinks there and drives
# sandbox B. The no-agent sibling, ../nested-sandboxes/, bakes the same
# minus Pi.
#
# Built and pushed by `setup.sh` (podman), then named by digest in the
# agent-demo template spec — the probe there (pi --version) is the proof this
# image baked Pi in. Nothing per-deployment (and no secret of any kind) goes
# in: the model key never enters any image or guest — the egress proxy swaps
# it in flight — and the model/endpoint choice is state, written into
# /workspace at run time, not image content.
#
# Pi arrives as files, not a build-time fetch: setup.sh installs it on the
# laptop into kit/pi (with --os=linux --cpu=x64, so a macOS or ARM laptop
# bakes the right platform natives for the KVM hosts), which this file
# COPYs in. Pure JS under a shrinkwrap, so nothing runs at build time.

ARG BASE_IMAGE=ghcr.io/rossoctl/moca-remote-worker@sha256:70f59799004e19c21ebfe55574bfc9face40238dff38e267ef27d75ffcd8b6c6
FROM ${BASE_IMAGE}
# The base runs as uid 1001 (group 0, the OpenShift pattern), which cannot
# write /usr/local — so the install runs as root and hands the image back:
USER root
COPY kit/node.tar.gz /tmp/node.tar.gz
COPY kit/mocactl.mjs /usr/local/lib/mocactl.mjs
COPY kit/pi/ /usr/local/pi/
RUN tar -xzf /tmp/node.tar.gz -C /usr/local --strip-components=1 \
 && rm /tmp/node.tar.gz \
 && printf '#!/bin/sh\nexec /usr/local/bin/node /usr/local/lib/mocactl.mjs "$@"\n' \
        > /usr/local/bin/mocactl \
 && chmod +x /usr/local/bin/mocactl \
 && printf '#!/bin/sh\nexec /usr/local/bin/node /usr/local/pi/node_modules/@earendil-works/pi-coding-agent/dist/cli.js "$@"\n' \
        > /usr/local/bin/pi \
 && chmod +x /usr/local/bin/pi
USER 1001
