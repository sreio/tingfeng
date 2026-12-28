SHELL := /bin/sh
VERSION ?= 1.0.1
COMPOSE ?= docker compose
BINARY := bin/tingfeng
.PHONY: help web build run test verify dev-api dev-web docker-build up down logs status setup-token reset-password backup upgrade
help:
	@echo "make up          拉取镜像并启动，未配置远程镜像时在本机构建"
	@echo "make setup-token 读取首次初始化令牌（仅终端显示）"
	@echo "make build       构建 Vue + Go 单文件程序"
	@echo "make run         构建并本地运行"
	@echo "make test        Go 竞态测试、前端逻辑与升级流程检查"
	@echo "make verify      完整测试、静态检查和生产构建"
	@echo "make backup      创建包含数据库与密钥的完整备份"
	@echo "make upgrade     拉取最新镜像、备份、升级，健康后清理被替换的镜像"
web:
	cd frontend && npm ci && npm run build
build: web
	mkdir -p bin
	CGO_ENABLED=0 go build -trimpath -ldflags="-s -w -X main.version=$(VERSION)" -o $(BINARY) ./cmd/tingfeng
run: build
	./$(BINARY) serve
test:
	go test -race ./...
	cd frontend && npm test
	sh scripts/upgrade_test.sh
verify: test build
	go vet ./...
dev-api:
	go run ./cmd/tingfeng
dev-web:
	cd frontend && npm ci && npm run dev
docker-build:
	docker build --build-arg VERSION=$(VERSION) -t tingfeng:local .
up:
	@image="$$($(COMPOSE) config --images)" || exit $$?; \
	case "$$image" in \
	  tingfeng:local) $(COMPOSE) up -d --build ;; \
	  '') echo '无法确定听风镜像' >&2; exit 1 ;; \
	  *) $(COMPOSE) up -d --no-build --pull always ;; \
	esac
upgrade:
	@COMPOSE="$(COMPOSE)" sh scripts/upgrade.sh
down:
	$(COMPOSE) down
logs:
	$(COMPOSE) logs --tail=100 -f
status:
	$(COMPOSE) ps
setup-token:
	@$(COMPOSE) cp tingfeng:/data/setup.token - | tar -xO
	@printf '\n'
reset-password:
	$(COMPOSE) exec tingfeng /tingfeng reset-password --confirm
backup:
	@mkdir -p -m 700 backups
	@stamp=$$(date +%Y%m%d-%H%M%S); \
	test ! -e "backups/$$stamp" || { echo "同名备份已存在，请稍后重试" >&2; exit 1; }; \
	$(COMPOSE) stop || exit 1; \
	trap '$(COMPOSE) start >/dev/null' EXIT; \
	$(COMPOSE) cp tingfeng:/data backups/$$stamp && \
	printf '已备份到 backups/%s。包含密钥，请私密保管。\n' "$$stamp"
