---
name: github-workflow
description: Repository-aware GitHub Actions workflow engineering for internal repositories. Provide black-box, step-by-step guidance to generate standardized workflows across project types (`infra`, `java`, `vue`, `python`, `go`), then validate and render files automatically. Use when tasks involve CI/CD bootstrap, workflow creation, workflow refactoring, config derivation, or workflow correctness checks.
---

# Purpose

Use this skill to make GitHub Actions workflow generation deterministic and standardized for internal repositories.

Default to black-box interaction for end users:

- ask one question at a time
- avoid exposing internal file paths unless user explicitly asks
- convert answers into config values internally
- validate and generate files automatically

If the user asks for details, reveal file-level implementation and paths.

Treat `config.yaml` as the canonical source of truth in this repository.
Generate workflow from config deterministically. Do not depend on repository `vars.*` overrides unless explicitly requested.

Apply a configuration-first workflow:
1. inspect repository state
2. detect project type
3. derive or patch config
4. validate config
5. create, review, or optimize workflow files
6. summarize assumptions and unresolved items

# Repository Inputs

Inspect these before changing anything:

1. `ACTION.md`
2. `.github/workflows/config.yaml`
3. `.agents/skills/github-workflow/refs/config.template.yaml`
4. `.agents/skills/github-workflow/refs/config.example.*.yaml`
5. `.github/workflows/*.yml`
6. `Dockerfile` / `Dockerfile.*` / `docker/*`
7. build entrypoints:
   - Java: `pom.xml`, `build.gradle`, `build.gradle.kts`
   - Vue/Node: `package.json`, `pnpm-lock.yaml`, `yarn.lock`
   - Python: `pyproject.toml`, `requirements.txt`, `poetry.lock`
   - Go: `go.mod`

# Black-Box Question Flow

When the user asks to "create workflow", "bootstrap CI", or similar, run this guided flow.
Ask one concise question at a time in this order:

1. Project type (`infra|java|vue|python|go`)
2. Service name
3. Registry name and image name
4. Main branch name and whether non-main branches should build
5. Trigger scope (all changes vs selected paths)
6. Docker context and Dockerfile location
7. Build command (non-`infra` only)

Do not ask users for internal repository file paths like template/script locations.
Internally map answers to the canonical config and generate outputs.

# Project Type Detection

Choose exactly one primary type:

- `infra`: Docker-centric repository with no required application compile step.
- `java`: `pom.xml` or Gradle build files present.
- `vue`: `package.json` with frontend build scripts and JS framework layout.
- `python`: `pyproject.toml` or `requirements.txt` with Python runtime layout.
- `go`: `go.mod` present and Go build target exists.

If multiple signals exist, prefer the dominant service path and document assumptions.

# Configuration Contract

The canonical schema is:
`.agents/skills/github-workflow/refs/config.template.yaml`

Rules:

- Preserve exact key structure from template.
- Treat missing required keys as invalid.
- Treat ad-hoc keys as invalid.
- If config is missing, copy template first, then fill values.
- Start from the nearest project example:
  - `config.example.infra.yaml`
  - `config.example.java.yaml`
  - `config.example.vue.yaml`
  - `config.example.python.yaml`
  - `config.example.go.yaml`

Run validator before creating or patching workflow:

```bash
ruby .agents/skills/github-workflow/scripts/validate_config.rb \
  .github/workflows/config.yaml \
  .agents/skills/github-workflow/refs/config.template.yaml
```

Render workflow only after validation passes:

```bash
ruby .agents/skills/github-workflow/scripts/render_workflow.rb \
  --config .github/workflows/config.yaml
```

For deterministic black-box execution in terminal environments, run the wizard:

```bash
ruby .agents/skills/github-workflow/scripts/wizard.rb
```

# Build and Artifact Rules

Apply these cross-field rules:

1. `infra`
   - `build.enabled` must be `false`
   - `build.tool` must be `none`
   - `artifact.copy_to_docker_context` must be `false`
2. non-`infra` (`java|vue|python|go`)
   - `build.enabled` must be `true`
   - `build.tool` must not be `none`
   - `build.command` must be non-empty
3. artifact copy
   - if `artifact.copy_to_docker_context` is `true`:
     - `artifact.enabled` must be `true`
     - `artifact.paths` must be non-empty

# Mode Selection

Choose one primary mode:

- `bootstrap`: `.github/` or `.github/workflows/` missing.
- `config-init`: workflow directory exists, but config missing/incomplete.
- `create`: config valid, but no suitable workflow exists.
- `review`: suitable workflow exists and user asks for analysis/check.
- `optimize`: suitable workflow exists and user asks for standardization/improvement.

# Workflow Generation Standards

Generated or patched workflows must satisfy:

1. branch-aware tagging
   - main branch uses immutable SHA-based or release tags
   - non-main branches use preview/test tags with sanitized branch names
2. no implicit `latest` unless explicitly enabled in config
3. summary output to `GITHUB_STEP_SUMMARY`
4. least privilege permissions
5. no plaintext credentials in workflow
6. registry push behavior aligned with `image.*` config

For project-specific build steps:

- `java`: setup JDK and run configured Maven/Gradle command
- `vue`: setup Node and run configured package manager command
- `python`: setup Python and run configured command
- `go`: setup Go and run configured command
- `infra`: skip compile stage and go directly to Docker build/push

# Operating Flow

## Phase 1: Inspect

Inspect repository and collect:

- workflow files
- config status
- project type signals
- Docker context and Dockerfile location
- build entrypoint files

## Phase 2: Prepare Config

- choose closest `config.example.*.yaml`
- fill repository-specific values
- preserve template structure
- in black-box mode, fill values from user answers without requiring path knowledge

## Phase 3: Validate Config

- run validator script
- fix all schema and cross-field violations before generating workflow

## Phase 4: Create or Patch Workflow

- prefer patching existing workflow over duplicate file creation
- align behavior to config and repository CI/CD rules (`ACTION.md`)
- use `scripts/render_workflow.rb` for deterministic generation when standardization is the primary goal

## Phase 5: Report

Always provide:

- selected mode
- project type
- key findings
- assumptions
- unresolved items
- proposed or applied changes

# Output Contract

Use this response structure:

## Mode
[bootstrap | config-init | create | review | optimize]

## Project Type
[infra | java | vue | python | go]

## Repository State
- ...

## Findings
- ...

## Assumptions
- ...

## Unresolved Items
- ...

## Proposed Changes
- ...

## Next Steps
- ...
