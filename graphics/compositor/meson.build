# meson.build — OpenGame OS Compositor
# ======================================
# Build system for ogos-compositor, a wlroots-based Wayland compositor.
#
# Usage:
#   meson setup build [options]
#   ninja -C build
#   ninja -C build install
#
# Common configure options:
#   -Dbuildtype=release          — optimized build (default: debugoptimized)
#   -Dbuildtype=debug            — debug build with assertions
#   -Db_lto=true                 — link-time optimization (release builds)
#   -Db_sanitize=address         — AddressSanitizer (debug only)
#   --prefix=/usr                — install prefix
#   --libdir=lib/x86_64-linux-gnu — library install path
#
# Requirements:
#   wlroots >= 0.17.0
#   wayland-server >= 1.21
#   wayland-protocols >= 1.32
#   xkbcommon >= 1.5.0
#   pixman-1 >= 0.42.0
#   libdrm >= 2.4.113
#   libinput >= 1.21.0
#
# SPDX-License-Identifier: MIT
# Copyright (c) 2024 OpenGame OS Project

project(
  'ogos-compositor',
  'c',
  version: '0.1.0',
  license: 'MIT',
  meson_version: '>= 1.0.0',
  default_options: [
    'c_std=c11',
    'buildtype=debugoptimized',
    'warning_level=2',
    'werror=false',       # set true in CI
  ],
)

# ============================================================
# Compiler and flags
# ============================================================

cc = meson.get_compiler('c')

# Feature test macros
add_project_arguments(
  [
    '-D_POSIX_C_SOURCE=200809L',
    '-D_GNU_SOURCE',
    # Expose all wlroots APIs (some are gated behind WLR_USE_UNSTABLE).
    # wlroots 0.17 requires this for scene graph and direct scanout APIs.
    '-DWLR_USE_UNSTABLE',
  ],
  language: 'c',
)

# Extra warning flags (not all are in -Wall/-Wextra by default)
extra_warnings = [
  '-Wno-unused-parameter',   # wlroots callbacks often have unused params
  '-Wshadow',
  '-Wformat=2',
  '-Wformat-security',
  '-Wimplicit-fallthrough',
  '-Wstrict-prototypes',
  '-Wmissing-prototypes',
  '-Wmissing-declarations',
  '-Wnull-dereference',
  '-Wdouble-promotion',
]

# Only add warning flags that the compiler actually supports.
add_project_arguments(
  cc.get_supported_arguments(extra_warnings),
  language: 'c',
)

# Hardening flags for release builds
if get_option('buildtype') == 'release'
  hardening_flags = [
    '-fstack-protector-strong',
    '-D_FORTIFY_SOURCE=2',
    '-fPIE',
  ]
  add_project_arguments(
    cc.get_supported_arguments(hardening_flags),
    language: 'c',
  )
  add_project_link_arguments(
    cc.get_supported_link_arguments(['-pie', '-Wl,-z,relro', '-Wl,-z,now']),
    language: 'c',
  )
endif

# ============================================================
# Dependencies
# ============================================================

# wlroots — the core dependency. Version 0.17+ required for:
#   - wlr_scene_output_state_options (direct scanout control)
#   - wlr_output_state API (replaces old wlr_output_enable)
#   - wlr_linux_dmabuf_v1_create_with_renderer
#   - wlr_xdg_toplevel_try_from_wlr_surface
#   - wlr_fractional_scale_manager_v1
dep_wlroots = dependency(
  'wlroots-0.18',
  required: false,
  version: '>= 0.18.0',
)
if not dep_wlroots.found()
  dep_wlroots = dependency(
    'wlroots-0.17',
    required: true,
    version: '>= 0.17.0',
  )
endif

# Wayland server library
dep_wayland_server = dependency(
  'wayland-server',
  required: true,
  version: '>= 1.21.0',
)

# wayland-protocols — for generating protocol headers
dep_wayland_protocols = dependency(
  'wayland-protocols',
  required: true,
  version: '>= 1.32',
)

# XKB common — keyboard layout handling
dep_xkbcommon = dependency(
  'xkbcommon',
  required: true,
  version: '>= 1.5.0',
)

# pixman — 2D pixel manipulation (used internally by some wlroots renderers)
dep_pixman = dependency(
  'pixman-1',
  required: true,
  version: '>= 0.42.0',
)

# libdrm — DRM/KMS interface for GPU and output management
dep_libdrm = dependency(
  'libdrm',
  required: true,
  version: '>= 2.4.113',
)

# libinput — input device handling
dep_libinput = dependency(
  'libinput',
  required: true,
  version: '>= 1.21.0',
)

# math library (for frame timing calculations)
dep_math = cc.find_library('m', required: false)

# ============================================================
# Wayland protocol code generation
# ============================================================
# Some wlroots protocols need generated C/header stubs.
# wlroots's pkg-config provides the path to its protocol XML files.

wayland_scanner = find_program('wayland-scanner', required: true)

# Get the wayland-protocols and wlroots data directories.
wayland_protocols_dir = dep_wayland_protocols.get_variable('pkgdatadir')

# Helper to generate protocol header + source from an XML file.
# Returns a list [header_file, source_file].
#
# protocol_xml: path to the .xml file
# protocol_name: base name for generated files (e.g., 'xdg-shell')
#
# Generated files land in the build directory.
generate_protocol = generator(
  wayland_scanner,
  output: ['@BASENAME@-protocol.h', '@BASENAME@-protocol.c'],
  arguments: [
    '@0@'.format(wayland_scanner.full_path()),
    'server-header', '@INPUT@', '@OUTPUT0@',
    # Second invocation is handled by the custom_target below;
    # meson generator runs once per output — we use custom_target instead.
  ],
)

# Use custom_target for multi-output wayland-scanner invocations.
# This generates the stable/xdg-shell protocol stubs.
xdg_shell_xml = join_paths(
  wayland_protocols_dir, 'stable', 'xdg-shell', 'xdg-shell.xml'
)

xdg_shell_header = custom_target(
  'xdg-shell-server-header',
  input:   xdg_shell_xml,
  output:  'xdg-shell-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'],
)

xdg_shell_source = custom_target(
  'xdg-shell-server-source',
  input:   xdg_shell_xml,
  output:  'xdg-shell-protocol.c',
  command: [wayland_scanner, 'private-code', '@INPUT@', '@OUTPUT@'],
)

# linux-dmabuf (unstable v1)
linux_dmabuf_xml = join_paths(
  wayland_protocols_dir, 'unstable', 'linux-dmabuf', 'linux-dmabuf-unstable-v1.xml'
)

linux_dmabuf_header = custom_target(
  'linux-dmabuf-server-header',
  input:   linux_dmabuf_xml,
  output:  'linux-dmabuf-unstable-v1-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'],
)

# Presentation time (stable)
presentation_time_xml = join_paths(
  wayland_protocols_dir, 'stable', 'presentation-time', 'presentation-time.xml'
)

presentation_time_header = custom_target(
  'presentation-time-server-header',
  input:   presentation_time_xml,
  output:  'presentation-time-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'],
)

# viewporter (stable)
viewporter_xml = join_paths(
  wayland_protocols_dir, 'stable', 'viewporter', 'viewporter.xml'
)

viewporter_header = custom_target(
  'viewporter-server-header',
  input:   viewporter_xml,
  output:  'viewporter-protocol.h',
  command: [wayland_scanner, 'server-header', '@INPUT@', '@OUTPUT@'],
)

# Collect all generated sources and headers.
generated_sources = [
  xdg_shell_source,
]

generated_headers = [
  xdg_shell_header,
  linux_dmabuf_header,
  presentation_time_header,
  viewporter_header,
]

# ============================================================
# Source files
# ============================================================

compositor_sources = files(
  'ogos-compositor.c',
)

# ============================================================
# Include directories
# ============================================================

# Include the build directory so generated headers are found.
compositor_includes = include_directories('.')

# ============================================================
# Executable
# ============================================================

ogos_compositor = executable(
  'ogos-compositor',
  sources: [
    compositor_sources,
    generated_sources,
    generated_headers,
  ],
  include_directories: compositor_includes,
  dependencies: [
    dep_wlroots,
    dep_wayland_server,
    dep_xkbcommon,
    dep_pixman,
    dep_libdrm,
    dep_libinput,
    dep_math,
  ],
  install: true,
  install_dir: get_option('bindir'),
  # Link-time flags:
  #   -Wl,--as-needed: only link libraries actually referenced.
  link_args: cc.get_supported_link_arguments(['-Wl,--as-needed']),
  # Build ID for debuginfo (crash report symbolization).
  c_args: [
    '-DOGOS_BUILD_VERSION="@0@"'.format(meson.project_version()),
    '-DOGOS_BUILD_DATE="@0@"'.format(
      run_command('date', '-u', '+%Y-%m-%d', check: false).stdout().strip()
    ),
  ],
)

# ============================================================
# systemd service unit
# ============================================================

# Install a systemd user service unit to launch the compositor.
# The service is activated by the login session (seat0).
systemd_user_unit_dir = join_paths(
  get_option('prefix'),
  'lib', 'systemd', 'user',
)

configure_file(
  input:         'ogos-compositor.service.in',
  output:        'ogos-compositor.service',
  configuration: {
    'BINDIR':      join_paths(get_option('prefix'), get_option('bindir')),
    'VERSION':     meson.project_version(),
  },
  install:       true,
  install_dir:   systemd_user_unit_dir,
)

# ============================================================
# Man page (optional, requires scdoc)
# ============================================================

scdoc = find_program('scdoc', required: false)
if scdoc.found()
  man_page = custom_target(
    'ogos-compositor.1',
    input:   'ogos-compositor.1.scd',
    output:  'ogos-compositor.1',
    command: [scdoc],
    feed:    true,
    capture: true,
    install: true,
    install_dir: join_paths(get_option('mandir'), 'man1'),
  )
endif

# ============================================================
# Desktop entry (for launch from a display manager)
# ============================================================

install_data(
  'ogos-compositor.desktop',
  install_dir: join_paths(
    get_option('datadir'), 'wayland-sessions'
  ),
)

# ============================================================
# Configuration summary
# ============================================================

summary(
  {
    'Version':          meson.project_version(),
    'Build type':       get_option('buildtype'),
    'Prefix':           get_option('prefix'),
    'C compiler':       cc.get_id() + ' ' + cc.version(),
    'wlroots':          dep_wlroots.version(),
    'wayland-server':   dep_wayland_server.version(),
    'xkbcommon':        dep_xkbcommon.version(),
    'pixman':           dep_pixman.version(),
    'libdrm':           dep_libdrm.version(),
    'libinput':         dep_libinput.version(),
    'scdoc (man page)': scdoc.found(),
    'systemd unit dir': systemd_user_unit_dir,
  },
  section: 'ogos-compositor configuration',
)
