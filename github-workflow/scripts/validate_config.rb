#!/usr/bin/env ruby
# frozen_string_literal: true

require "yaml"

module GithubWorkflowSkill
  module ConfigValidation
    module_function

    PROJECT_TYPES = %w[infra java vue python go].freeze
    BUILD_TOOLS = {
      "infra" => %w[none].freeze,
      "java" => %w[maven gradle custom].freeze,
      "vue" => %w[npm pnpm yarn custom].freeze,
      "python" => %w[pip poetry custom].freeze,
      "go" => %w[go custom].freeze
    }.freeze

    def load_yaml(path)
      YAML.safe_load(
        File.read(path),
        permitted_classes: [],
        permitted_symbols: [],
        aliases: false
      )
    rescue Errno::ENOENT
      abort("ERROR: file not found: #{path}")
    rescue Psych::Exception => e
      abort("ERROR: invalid YAML in #{path}: #{e.message}")
    end

    def validate(template, config)
      errors = []
      compare_schema(template, config, "$", errors)
      rule_check(config, errors) if errors.empty?
      errors
    end

    def compare_schema(template, actual, path, errors)
      case template
      when Hash
        unless actual.is_a?(Hash)
          errors << "#{path}: expected object, got #{actual.class}"
          return
        end

        template_keys = template.keys
        actual_keys = actual.keys
        missing = template_keys - actual_keys
        extra = actual_keys - template_keys

        missing.each { |k| errors << "#{path}: missing key '#{k}'" }
        extra.each { |k| errors << "#{path}: unexpected key '#{k}'" }

        (template_keys & actual_keys).each do |k|
          child_path = path == "$" ? "$.#{k}" : "#{path}.#{k}"
          compare_schema(template[k], actual[k], child_path, errors)
        end
      when Array
        unless actual.is_a?(Array)
          errors << "#{path}: expected array, got #{actual.class}"
          return
        end
      when TrueClass, FalseClass
        unless actual == true || actual == false
          errors << "#{path}: expected boolean, got #{actual.class}"
        end
      when Integer
        errors << "#{path}: expected integer, got #{actual.class}" unless actual.is_a?(Integer)
      when Float
        errors << "#{path}: expected float, got #{actual.class}" unless actual.is_a?(Numeric)
      else
        errors << "#{path}: expected string, got #{actual.class}" unless actual.is_a?(String)
      end
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end

    def rule_check(config, errors)
      project_type = config.dig("repository", "project_type")
      unless PROJECT_TYPES.include?(project_type)
        errors << "$.repository.project_type: must be one of #{PROJECT_TYPES.join(', ')}"
        return
      end

      build = config["build"] || {}
      artifact = config["artifact"] || {}
      docker = config["docker"] || {}
      workflow = config["workflow"] || {}
      trigger = config["trigger"] || {}
      image = config["image"] || {}
      tags = image["tags"] || {}

      build_tool = build["tool"]
      allowed_build_tools = BUILD_TOOLS.fetch(project_type, [])
      unless allowed_build_tools.include?(build_tool)
        errors << "$.build.tool: invalid for project_type=#{project_type}; allowed=#{allowed_build_tools.join(', ')}"
      end

      if project_type == "infra"
        errors << "$.build.enabled: must be false for infra" unless build["enabled"] == false
        errors << "$.build.tool: must be 'none' for infra" unless build_tool == "none"
        if artifact["copy_to_docker_context"] != false
          errors << "$.artifact.copy_to_docker_context: must be false for infra"
        end
      else
        errors << "$.build.enabled: must be true for non-infra projects" unless build["enabled"] == true
        errors << "$.build.tool: must not be 'none' for non-infra projects" if build_tool == "none"
        if blank?(build["command"]) || !build["command"].is_a?(String)
          errors << "$.build.command: must be a non-empty string for non-infra projects"
        end
      end

      if build["enabled"] == true && blank?(build["workdir"])
        errors << "$.build.workdir: must be non-empty when build.enabled=true"
      end

      if artifact["enabled"] == true && !(artifact["paths"].is_a?(Array) && !artifact["paths"].empty?)
        errors << "$.artifact.paths: must be non-empty when artifact.enabled=true"
      end

      if artifact["copy_to_docker_context"] == true
        errors << "$.artifact.enabled: must be true when copy_to_docker_context is true" unless artifact["enabled"] == true
        unless artifact["paths"].is_a?(Array) && !artifact["paths"].empty?
          errors << "$.artifact.paths: must be non-empty when copy_to_docker_context is true"
        end
      end

      errors << "$.docker.context: must be non-empty" if blank?(docker["context"])
      errors << "$.docker.dockerfile: must be non-empty" if blank?(docker["dockerfile"])
      if blank?(docker["platform"])
        errors << "$.docker.platform: must be non-empty"
      end

      errors << "$.workflow.name: must be non-empty" if blank?(workflow["name"])
      if blank?(workflow["file"])
        errors << "$.workflow.file: must be non-empty"
      elsif workflow["file"].to_s !~ %r{\.ya?ml\z}
        errors << "$.workflow.file: must end with .yml or .yaml"
      end

      main_branch = trigger.dig("branches", "main")
      errors << "$.trigger.branches.main: must be non-empty" if blank?(main_branch)
      if trigger.dig("paths", "enabled") == true
        includes = trigger.dig("paths", "include")
        excludes = trigger.dig("paths", "exclude")
        has_include = includes.is_a?(Array) && !includes.empty?
        has_exclude = excludes.is_a?(Array) && !excludes.empty?
        errors << "$.trigger.paths: include or exclude must be set when enabled=true" unless has_include || has_exclude
      end

      errors << "$.image.registry_host: must be non-empty" if blank?(image["registry_host"])
      errors << "$.image.registry_name: must be non-empty" if blank?(image["registry_name"])
      errors << "$.image.image_name: must be non-empty" if blank?(image["image_name"])

      unless tags["main"].is_a?(Array) && !tags["main"].empty?
        errors << "$.image.tags.main: must be a non-empty array"
      end
      unless tags["others"].is_a?(Array) && !tags["others"].empty?
        errors << "$.image.tags.others: must be a non-empty array"
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  config_path = ARGV[0] || ".github/workflows/config.yaml"
  template_path = ARGV[1] || File.expand_path("../refs/config.template.yaml", __dir__)

  template = GithubWorkflowSkill::ConfigValidation.load_yaml(template_path)
  config = GithubWorkflowSkill::ConfigValidation.load_yaml(config_path)
  errors = GithubWorkflowSkill::ConfigValidation.validate(template, config)

  if errors.empty?
    puts "OK: config is valid against template and rule checks"
    exit 0
  end

  puts "INVALID CONFIG:"
  errors.each { |e| puts " - #{e}" }
  exit 1
end
