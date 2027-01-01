//
//  libroot.h
//  WhaleCompat
//
//  Minimal build shim for TrollStore RootHelper's `#import <libroot.h>`.
//  The pinned RootHelper sources only include this header; no libroot symbol
//  is referenced by the direct clang build.  A real Theos/libroot SDK can
//  replace this include path via --extra-include-dirs.
//

#ifndef WC_LIBROOT_SHIM_H
#define WC_LIBROOT_SHIM_H

#endif
