# The one source of the native plugin version: release-version beside this file,
# which only the release source bundle carries. Without it the build says dev.
SHOWMESH_VERSION_FILE := $(dir $(lastword $(MAKEFILE_LIST)))release-version
SHOWMESH_PLUGIN_VERSION ?= $(shell cat $(SHOWMESH_VERSION_FILE) 2>/dev/null)
VERSION_DEFINE = -DSHOWMESH_PLUGIN_VERSION='"$(or $(strip $(SHOWMESH_PLUGIN_VERSION)),dev)"'
