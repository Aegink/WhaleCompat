//
//  WhaleCompat-Bridging-Header.h
//  小鲸兼容：仅桥接 CoreKit 与 RootBridge 已冻结的 ObjC/C 接口。
//
//  Xcode Build Settings:
//  Header Search Paths += $(SRCROOT)/Sources/CoreBridge
//                      $(SRCROOT)/Sources/RootBridge
//  Other Linker Flags += -lz
//  若 Build 负责人将 WCXZExtract.c 放入 App target，无需额外搜索路径。
//

#import "WhaleCore.h"
#import "WCSubprocess.h"
#import "WCXZExtract.h"
#import "WCZlibInflate.h"
