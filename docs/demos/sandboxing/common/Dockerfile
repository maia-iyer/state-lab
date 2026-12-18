# The nested-sandboxes demo's sandbox image: moca's remote-worker (bash,
# git, Python 3, ripgrep — what the deployment's own default template
# builds from) plus the two things it lacks and that demo's inner level
# needs: Node 22, to run mocactl, and mocactl itself. Dockerfile.agent,
# this directory, is the same plus Pi — what ../recursive-agent/ boots its
# A from.
#
# Built and pushed by setup.sh (podman), then named by digest in the
# template spec — the probe there is the proof this image baked the kit.
# Nothing per-deployment (and no secret of any kind) goes in: the
# placeholder auth file and the control-plane URL are state, written into
# /workspace at run time, not image content.
#
# Node and mocactl arrive as files, not fetches: setup.sh downloads them on
# the laptop (where your network trust lives) into kit/, which this file
# COPYs in. A build-time fetch would run inside podman's VM, whose network
# may not trust the source (and the .tar.xz variant would need xz, which
# the base image lacks — hence the .tar.gz).

ARG BASE_IMAGE=ghcr.io/rossoctl/moca-remote-worker@sha256:70f59799004e19c21ebfe55574bfc9face40238dff38e267ef27d75ffcd8b6c6
FROM ${BASE_IMAGE}
# The base runs as uid 1001 (group 0, the OpenShift pattern), which cannot
# write /usr/local — so the install runs as root and hands the image back:
USER root
COPY kit/node.tar.gz /tmp/node.tar.gz
COPY kit/mocactl.mjs /usr/local/lib/mocactl.mjs
RUN tar -xzf /tmp/node.tar.gz -C /usr/local --strip-components=1 \
 && rm /tmp/node.tar.gz \
 && printf '#!/bin/sh\nexec /usr/local/bin/node /usr/local/lib/mocactl.mjs "$@"\n' \
        > /usr/local/bin/mocactl \
 && chmod +x /usr/local/bin/mocactl
USER 1001
