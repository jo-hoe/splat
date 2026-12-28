# splat — Makefile
#
# Cross-platform: works under GNU Make on Windows (cmd.exe, Git Bash, WSL,
# msys2), macOS, and Linux. Detects the host OS and adjusts the shell and
# portable commands accordingly — no manual setup required.
#
# Targets (run `make help` for the live list):
#
#   build          — compile cmd/splat to ./bin/splat[.exe]
#   run            — go run ./cmd/splat with config.yaml
#   test           — go test ./... -race -count=1
#   test-short     — go test ./... -short
#   cover          — write coverage.out and print summary
#   cover-html     — open coverage.html in a browser (best-effort)
#   vet            — go vet ./...
#   lint           — golangci-lint run (skipped with a note if not installed)
#   fmt            — gofmt -w (and gofumpt if installed)
#   tidy           — go mod tidy + verify
#   clean          — remove ./bin and coverage artifacts
#   docker-build   — docker build -t splat:dev .
#   docker-run     — docker run with the three documented mount points
#   ci             — vet + test + lint, the same checks CI runs
#   help           — print the target list

# ----------------------------------------------------------------------------
# OS detection and portable shell / command setup.

ifeq ($(OS),Windows_NT)
  # Running under cmd.exe or PowerShell.
  SHELL     := cmd.exe
  .SHELLFLAGS := /C
  # mkdir on cmd.exe creates intermediate dirs by default and silently
  # ignores already-existing directories when 2>nul is appended.
  MKDIR_P   := mkdir 2>nul ||:
  RM_RF     := rmdir /S /Q
  # Forward-slash path used by Docker volume mounts (works on all engines).
  CURDIR_FWD := $(subst \,/,$(CURDIR))
else
  SHELL     := bash
  .SHELLFLAGS := -eu -o pipefail -c
  MKDIR_P   := mkdir -p
  RM_RF     := rm -rf
  CURDIR_FWD := $(CURDIR)
endif

# Paths and naming.
PKG          := github.com/jo-hoe/splat
BIN_DIR      := bin
BIN_NAME     := splat$(shell go env GOEXE)
BIN          := $(BIN_DIR)/$(BIN_NAME)

# CONFIG defaults to config.local.yaml when it exists (local dev), otherwise
# config.yaml (Docker / CI). Override with: make run CONFIG=myconfig.yaml
CONFIG       ?= $(if $(wildcard config.local.yaml),config.local.yaml,config.yaml)
# DOCKER_CONFIG is always the committed config.yaml — it is mounted into the
# container at /etc/splat/config.yaml and must use the Docker paths (/data, /cache).
DOCKER_CONFIG ?= config.yaml
# PHOTOS_DIR is the host directory holding your images; it is mounted onto
# /data in the container (config source.local.root). Point it at wherever your
# images actually live:
#   make docker-run PHOTOS_DIR=D:/Photos/2026     (absolute path, used as-is)
#   make docker-run PHOTOS_DIR=./some/subdir      (relative to the repo root)
# An absolute path (leading "/" or a "X:/" drive letter) is passed straight to
# the mount; anything else is resolved against the repo root.
PHOTOS_DIR   ?= ./photos
# Absolute if it starts with "/" (Unix) or contains ":/" (Windows drive, e.g.
# D:/Photos). GNU make patterns only wildcard on "%", so the drive case is
# detected with findstring rather than a pattern.
photos_abs   := $(or $(filter /%,$(PHOTOS_DIR)),$(findstring :/,$(PHOTOS_DIR)))
PHOTOS_MOUNT := $(if $(photos_abs),$(PHOTOS_DIR),$(CURDIR_FWD)/$(PHOTOS_DIR))
# The thumbnail cache lives in a Docker-managed named volume, not a host bind
# mount: a host mount is root-owned on creation and breaks writes for the
# nonroot container uid (65532), which 500s every /thumb/* request. The cache
# is disposable (regenerated on demand), so it does not need to live on the host.
CACHE_VOLUME ?= splat-cache

DOCKER_IMAGE ?= splat:dev

# Build flags. -trimpath strips local paths from the binary; -s -w strips the
# symbol/DWARF tables. CGO is disabled so distroless can run the binary.
LDFLAGS      := -s -w
GO_BUILDFLAGS := -trimpath -ldflags='$(LDFLAGS)'

# ----------------------------------------------------------------------------
# Default target.

.DEFAULT_GOAL := help

# ----------------------------------------------------------------------------
# Phony declaration (every target here has no on-disk artifact tracked by make).

include help.mk

.PHONY: build run test test-short test-e2e cover cover-html vet lint fmt tidy clean \
        docker-build docker-run ci tools

# ----------------------------------------------------------------------------
# Build & run.

build: ## Compile the splat binary into ./bin
	$(MKDIR_P) $(BIN_DIR)
	CGO_ENABLED=0 go build $(GO_BUILDFLAGS) -o $(BIN) ./cmd/splat
	@echo "built $(BIN)"

run: ## Run splat from source against $(CONFIG) (default: config.yaml)
	go run ./cmd/splat --config $(CONFIG)

# ----------------------------------------------------------------------------
# Test, coverage, lint.

test: ## Run all tests with the race detector
	go test ./... -race -count=1

test-short: ## Run tests with -short (skip integration where supported)
	go test ./... -short -count=1

cover: ## Produce coverage.out and print the summary
	go test ./... -coverprofile=coverage.out -covermode=atomic -count=1
	go tool cover -func=coverage.out | tail -n 20

cover-html: cover ## Generate coverage.html (open it manually)
	go tool cover -html=coverage.out -o coverage.html
	@echo "wrote coverage.html"

vet: ## go vet ./...
	go vet ./...

ifeq ($(OS),Windows_NT)
lint: ## Run golangci-lint if installed; print a note otherwise
	where golangci-lint >nul 2>&1 && golangci-lint run || echo golangci-lint not installed

fmt: ## gofmt -w; also gofumpt if installed
	gofmt -w .
	where gofumpt >nul 2>&1 && gofumpt -w . || echo gofumpt not installed
else
lint: ## Run golangci-lint if installed; print a note otherwise
	@if command -v golangci-lint >/dev/null 2>&1 ; then \
	    golangci-lint run ; \
	else \
	    echo "golangci-lint not installed; skipping (install: https://golangci-lint.run/usage/install/)" ; \
	fi

fmt: ## gofmt -w; also gofumpt if installed
	gofmt -w .
	@if command -v gofumpt >/dev/null 2>&1 ; then \
	    gofumpt -w . ; \
	else \
	    echo "gofumpt not installed; skipping (install: go install mvdan.cc/gofumpt@latest)" ; \
	fi
endif

tidy: ## go mod tidy && go mod verify
	go mod tidy
	go mod verify

# ----------------------------------------------------------------------------
# Aggregates.

ci: vet test lint ## Same checks CI runs (vet + race tests + lint)

# ----------------------------------------------------------------------------
# Docker.

docker-build: ## Build the production container image
	docker build -t $(DOCKER_IMAGE) .

docker-run: docker-build ## Run the container with the documented mounts
	$(MKDIR_P) "$(PHOTOS_MOUNT)"
	docker run --rm -p 8080:8080 -v "$(PHOTOS_MOUNT):/data:rw" -v "$(CACHE_VOLUME):/cache:rw" -v "$(CURDIR_FWD)/$(DOCKER_CONFIG):/etc/splat/config.yaml:ro" $(DOCKER_IMAGE)

test-e2e: ## Run the Dockerized Playwright e2e suite (app + browser in compose)
	docker compose -f docker-compose.test.yaml up --build --abort-on-container-exit --exit-code-from e2e
	docker compose -f docker-compose.test.yaml down -v

test-e2e: ## Run the Dockerized Playwright e2e suite (app + browser in compose)
	docker compose -f docker-compose.test.yaml up --build --abort-on-container-exit --exit-code-from e2e
	docker compose -f docker-compose.test.yaml down -v

# ----------------------------------------------------------------------------
# Cleanup.

clean: ## Remove build outputs and coverage artifacts
	$(RM_RF) $(BIN_DIR) coverage.out coverage.html

# ----------------------------------------------------------------------------
# Optional dev tools (informational).

tools: ## Print install commands for optional dev tools
	@echo "go install mvdan.cc/gofumpt@latest"
	@echo "see https://golangci-lint.run/usage/install/ for golangci-lint"
