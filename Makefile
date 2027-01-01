SHELL := /bin/bash
ROOT := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
PYTHON ?= python3

.PHONY: all help deps icon xcodeproj tipa release test test-security integration corekit swift patcher rootbridge clean

all: tipa

help:
	@printf '%s\n' \
	  'make tipa          # macOS 一键构建并打包固定名 dist/WhaleCompat.tipa' \
	  'make release       # 同 tipa，显式 Release（不内嵌预编译引擎包）' \
	  'make icon          # 生成 App 图标（纯 stdlib PNG）' \
	  'make xcodeproj     # 重新生成 WhaleCompat.xcodeproj' \
	  'make deps          # 拉取/校验固定依赖' \
	  'make test          # 集成静态检查 + 各模块宿主测试' \
  'make test-security # 安全攻击用例与权限/白名单/归档安全回归测试' \
	  'make integration   # 仅运行 Tests/integration/verify_project.py' \
	  'make clean         # 清理 build/dist/DerivedData（不删 Sources/Vendor）'

deps:
	$(PYTHON) Scripts/fetch_deps.py

icon:
	$(PYTHON) Scripts/generate_appicon.py

xcodeproj:
	$(PYTHON) Scripts/generate_xcodeproj.py

tipa:
	bash Scripts/build.sh --release --no-bundled-engine

release:
	bash Scripts/build.sh --release --no-bundled-engine

integration:
	$(PYTHON) Tests/integration/verify_project.py

test: integration
	@if [ -f Tests/corekit/run_tests.sh ]; then bash Tests/corekit/run_tests.sh; else echo '[make] skip CoreKit tests: Tests/corekit/run_tests.sh missing'; fi
	@if [ -f Tests/swift/run_tests.sh ]; then bash Tests/swift/run_tests.sh; else echo '[make] skip Swift Engine tests: Tests/swift/run_tests.sh missing'; fi
	@if [ -f Tests/patcher/run_tests.py ]; then $(PYTHON) Tests/patcher/run_tests.py; else echo '[make] skip Patcher tests: missing script'; fi
	@if [ -f Tests/rootbridge/run.sh ]; then bash Tests/rootbridge/run.sh; else echo '[make] skip RootBridge tests: missing script'; fi

test-security:
	bash Tests/security/app_safety/run_tests.sh
	bash Tests/security/c_decomp/run_tests.sh
	bash Tests/security/rootbridge/run_tests.sh
	bash Tests/security/corekit/run_tests.sh
	bash Tests/security/app_runtime/run_tests.sh

clean:
	rm -rf build dist DerivedData Tests/swift/.build
	find . -type d -name __pycache__ -prune -exec rm -rf {} +
	find . -type f -name '*.pyc' -delete
