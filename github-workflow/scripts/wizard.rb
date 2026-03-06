#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require_relative "validate_config"
require_relative "render_workflow"

module GithubWorkflowSkill
  module Wizard
    module_function

    PROJECT_TYPES = %w[infra java vue python go].freeze
    BUILD_TOOL_OPTIONS = {
      "infra" => ["none"],
      "java" => %w[maven gradle custom],
      "vue" => %w[npm pnpm yarn custom],
      "python" => %w[pip poetry custom],
      "go" => %w[go custom]
    }.freeze
    DEFAULT_BUILD_COMMAND = {
      "maven" => "mvn -B -DskipTests package",
      "gradle" => "./gradlew build -x test",
      "npm" => "npm ci && npm run build",
      "pnpm" => "pnpm install --frozen-lockfile && pnpm build",
      "yarn" => "yarn install --frozen-lockfile && yarn build",
      "pip" => "python -m pip install -r requirements.txt",
      "poetry" => "poetry install --no-interaction",
      "go" => "go build -o build/app ./cmd/..."
    }.freeze
    DEFAULT_ARTIFACT_PATHS = {
      "java" => ["target/*.jar"],
      "vue" => ["dist/**"],
      "python" => [],
      "go" => ["build/app"]
    }.freeze

    def run
      template_path = File.expand_path("../refs/config.template.yaml", __dir__)
      config_path = File.expand_path("../../../../.github/workflows/config.yaml", __dir__)
      template = ConfigValidation.load_yaml(template_path)

      puts "GitHub Workflow Wizard"
      puts "Answer a few questions. Files will be generated automatically."
      puts

      repo_name = File.basename(Dir.pwd)

      project_type = ask_choice("Project type", PROJECT_TYPES, "infra")
      service_name = ask("Service name", repo_name)

      registry_host = ask("Registry host", "registry.digitalocean.com")
      registry_name = ask("Registry namespace/project", "cr-adx-us")
      image_name = ask("Image name", service_name)

      main_branch = ask("Main branch", "main")
      build_others = ask_yes_no("Build non-main branches?", true)

      use_path_filter = ask_yes_no("Enable path-based trigger filter?", true)
      include_paths = []
      if use_path_filter
        raw = ask(
          "Trigger include paths (comma-separated)",
          default_paths_for(project_type).join(",")
        )
        include_paths = split_csv(raw)
      end

      docker_context_default, dockerfile_default = docker_defaults_for(project_type)
      docker_context = ask("Docker context", docker_context_default)
      dockerfile = ask("Dockerfile", dockerfile_default)
      docker_platform = ask("Docker platforms", "linux/amd64,linux/arm64")

      build_enabled = project_type != "infra"
      build_tool = "none"
      build_command = ""
      build_workdir = "."
      artifact_enabled = false
      artifact_paths = []
      copy_artifact = false

      if build_enabled
        build_tool = ask_choice("Build tool", BUILD_TOOL_OPTIONS.fetch(project_type), BUILD_TOOL_OPTIONS.fetch(project_type).first)
        suggested_command = DEFAULT_BUILD_COMMAND[build_tool] || ""
        build_command = ask("Build command", suggested_command)
        build_workdir = ask("Build working directory", ".")

        copy_artifact = ask_yes_no("Copy build artifacts into Docker context?", default_copy_artifact(project_type))
        if copy_artifact
          artifact_enabled = true
          suggested_paths = DEFAULT_ARTIFACT_PATHS.fetch(project_type, [])
          raw_paths = ask("Artifact paths (comma-separated)", suggested_paths.join(","))
          artifact_paths = split_csv(raw_paths)
        end
      end

      latest_on_main = ask_yes_no("Push 'latest' tag on main branch?", false)

      config = deep_dup(template)
      config["repository"]["service_name"] = service_name
      config["repository"]["project_type"] = project_type
      config["repository"]["multi_service"] = false
      config["repository"]["service_path"] = "."

      config["workflow"]["name"] = "docker-build-and-push"
      config["workflow"]["file"] = ".github/workflows/docker-build.yml"
      config["workflow"]["mode"] = "build-docker-push-summary"

      config["trigger"]["branches"]["main"] = main_branch
      config["trigger"]["branches"]["build_others"] = build_others
      config["trigger"]["branches"]["include"] = []
      config["trigger"]["branches"]["exclude"] = []
      config["trigger"]["paths"]["enabled"] = use_path_filter
      config["trigger"]["paths"]["include"] = include_paths
      config["trigger"]["paths"]["exclude"] = []

      config["docker"]["context"] = docker_context
      config["docker"]["dockerfile"] = dockerfile
      config["docker"]["platform"] = docker_platform
      config["docker"]["target"] = ""
      config["docker"]["build_args"] = []

      config["build"]["enabled"] = build_enabled
      config["build"]["tool"] = build_tool
      config["build"]["workdir"] = build_workdir
      config["build"]["command"] = build_command

      config["artifact"]["enabled"] = artifact_enabled
      config["artifact"]["paths"] = artifact_paths
      config["artifact"]["copy_to_docker_context"] = copy_artifact

      config["image"]["registry_host"] = registry_host
      config["image"]["registry_name"] = registry_name
      config["image"]["image_name"] = image_name
      config["image"]["tags"]["main"] = ["main-${SHORT_SHA}"]
      config["image"]["tags"]["others"] = ["preview-${SAFE_BRANCH}-${SHORT_SHA}"]
      config["image"]["tags"]["latest_on_main"] = latest_on_main

      FileUtils.mkdir_p(File.dirname(config_path))
      File.write(config_path, YAML.dump(config))

      errors = ConfigValidation.validate(template, config)
      unless errors.empty?
        puts "Config validation failed:"
        errors.each { |e| puts " - #{e}" }
        exit 1
      end

      RenderWorkflow.run(["--config", config_path])
      puts "Done. Workflow and config generated successfully."
    end

    def ask(label, default = nil)
      loop do
        prompt = default.nil? ? "#{label}: " : "#{label} [#{default}]: "
        print prompt
        value = STDIN.gets
        exit 1 if value.nil?
        value = value.strip
        value = default if value.empty? && !default.nil?
        return value unless value.nil? || value.strip.empty?
      end
    end

    def ask_choice(label, options, default)
      loop do
        answer = ask("#{label} (#{options.join('/')})", default)
        return answer if options.include?(answer)
        puts "Invalid choice. Allowed: #{options.join(', ')}"
      end
    end

    def ask_yes_no(label, default)
      default_text = default ? "y" : "n"
      loop do
        answer = ask("#{label} (y/n)", default_text).downcase
        return true if %w[y yes true].include?(answer)
        return false if %w[n no false].include?(answer)
        puts "Please answer y or n."
      end
    end

    def split_csv(raw)
      raw.to_s.split(",").map(&:strip).reject(&:empty?)
    end

    def deep_dup(value)
      Marshal.load(Marshal.dump(value))
    end

    def default_paths_for(project_type)
      return %w[docker/** helm/** .github/**] if project_type == "infra"
      [".github/**", "Dockerfile", "docker/**"]
    end

    def docker_defaults_for(project_type)
      if project_type == "infra"
        ["docker", "docker/Dockerfile"]
      else
        [".", "./Dockerfile"]
      end
    end

    def default_copy_artifact(project_type)
      %w[java vue go].include?(project_type)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  GithubWorkflowSkill::Wizard.run
end
