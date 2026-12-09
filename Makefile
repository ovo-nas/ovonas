# ovoNAS 开发便捷入口。所有目标都只是 cargo/npm 的薄包装，不隐藏参数。

CARGO ?= cargo
NPM ?= npm

.PHONY: help check fmt fmt-check clippy test build web web-dev dev-helper dev-core dev-ui clean

help:
	@echo "make check       # fmt + clippy + test"
	@echo "make fmt         # 格式化整个 workspace"
	@echo "make clippy      # clippy -D warnings"
	@echo "make test        # 运行所有测试"
	@echo "make build       # release 构建（Core/Helper/CLI）"
	@echo "make web         # 构建前端静态资源"
	@echo "make web-dev     # 前端开发服务器（代理到本机 Core）"
	@echo "make dev-helper  # 以 dev-auth 跑 Helper（仅本地开发，勿用于生产）"
	@echo "make dev-core    # 以当前用户跑 Core（调试用配置见 deploy/config.example.toml）"
	@echo "make dev-ui      # 一键启动本机体验实例（helper dev-auth + core + web/dist）"

check: fmt-check clippy test

fmt:
	$(CARGO) fmt --all

fmt-check:
	$(CARGO) fmt --all -- --check

clippy:
	$(CARGO) clippy --workspace --all-targets -- -D warnings

test:
	$(CARGO) test --workspace --all-targets

build:
	$(CARGO) build --release -p ovonas-core -p ovonas-helper -p ovonas-cli

web:
	cd web && $(NPM) ci && $(NPM) run build

web-dev:
	cd web && $(NPM) run dev

dev-helper:
	RUST_LOG=debug $(CARGO) run -p ovonas-helper --features dev-auth -- --config deploy/config.example.toml --socket /tmp/ovonas-helper.sock

dev-core:
	RUST_LOG=debug $(CARGO) run -p ovonas-core -- --config deploy/config.example.toml

dev-ui:
	./tools/dev-ui.sh

clean:
	$(CARGO) clean
