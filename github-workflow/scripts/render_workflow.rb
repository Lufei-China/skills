#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "optparse"
require_relative "validate_config"

module GithubWorkflowSkill
  module RenderWorkflow
    module_function

    def run(argv)
      options = parse_options(argv)
      template = ConfigValidation.load_yaml(options[:template])
      config = ConfigValidation.load_yaml(options[:config])
      errors = ConfigValidation.validate(template, config)
      abort_invalid(errors) unless errors.empty?

      workflow_content = build_workflow_content(config)
      output_path = options[:output] || config.dig("workflow", "file")
      abort("ERROR: missing output path (set workflow.file or pass --output)") if blank?(output_path)

      if options[:stdout]
        puts workflow_content
        return
      end

      FileUtils.mkdir_p(File.dirname(output_path))
      File.write(output_path, workflow_content)
      puts "Generated workflow: #{output_path}"
    end

    def parse_options(argv)
      options = {
        config: ".github/workflows/config.yaml",
        template: File.expand_path("../refs/config.template.yaml", __dir__),
        output: nil,
        stdout: false
      }

      OptionParser.new do |opts|
        opts.banner = "Usage: ruby render_workflow.rb [options]"
        opts.on("-c", "--config PATH", "Config YAML path") { |v| options[:config] = v }
        opts.on("-t", "--template PATH", "Template YAML path") { |v| options[:template] = v }
        opts.on("-o", "--output PATH", "Output workflow file path") { |v| options[:output] = v }
        opts.on("--stdout", "Print generated workflow to stdout") { options[:stdout] = true }
        opts.on("-h", "--help", "Show help") do
          puts opts
          exit 0
        end
      end.parse!(argv)

      options
    end

    def abort_invalid(errors)
      $stderr.puts "INVALID CONFIG:"
      errors.each { |e| $stderr.puts " - #{e}" }
      exit 1
    end

    def build_workflow_content(config)
      project_type = config.dig("repository", "project_type")
      service_name = config.dig("repository", "service_name")
      service_path = normalize_path(config.dig("repository", "service_path"))
      workflow_name = config.dig("workflow", "name")
      main_branch = config.dig("trigger", "branches", "main")
      docker_context = join_service_path(service_path, config.dig("docker", "context"))
      dockerfile = join_service_path(service_path, config.dig("docker", "dockerfile"))
      docker_target = config.dig("docker", "target")
      docker_platform = config.dig("docker", "platform")
      docker_build_args = as_array(config.dig("docker", "build_args"))
      image_registry_host = config.dig("image", "registry_host")
      image_registry_name = config.dig("image", "registry_name")
      image_name = config.dig("image", "image_name")
      main_tag_templates = as_array(config.dig("image", "tags", "main"))
      other_tag_templates = as_array(config.dig("image", "tags", "others"))
      latest_on_main = config.dig("image", "tags", "latest_on_main") == true
      build_enabled = config.dig("build", "enabled") == true
      build_tool = config.dig("build", "tool")
      build_command = config.dig("build", "command").to_s
      build_workdir = join_service_path(service_path, config.dig("build", "workdir"))
      artifact_enabled = config.dig("artifact", "enabled") == true
      artifact_copy = config.dig("artifact", "copy_to_docker_context") == true
      artifact_paths = as_array(config.dig("artifact", "paths")).map { |p| join_service_path(service_path, p) }
      summary_enabled = config.dig("summary", "enabled") == true
      summary_fields = as_array(config.dig("summary", "include"))
      trigger_branches = derive_trigger_branches(config)
      trigger_branch_excludes = as_array(config.dig("trigger", "branches", "exclude"))
      trigger_paths_enabled = config.dig("trigger", "paths", "enabled") == true
      trigger_paths_include = as_array(config.dig("trigger", "paths", "include")).map { |p| join_service_path(service_path, p) }
      trigger_paths_exclude = as_array(config.dig("trigger", "paths", "exclude")).map { |p| join_service_path(service_path, p) }

      lines = []
      lines << "name: #{yaml_quote(workflow_name)}"
      lines << ""
      lines << "on:"
      lines << "  push:"
      lines << "    branches:"
      trigger_branches.each { |b| lines << "      - #{yaml_quote(b)}" }
      unless trigger_branch_excludes.empty?
        lines << "    branches-ignore:"
        trigger_branch_excludes.each { |b| lines << "      - #{yaml_quote(b)}" }
      end
      if trigger_paths_enabled
        unless trigger_paths_include.empty?
          lines << "    paths:"
          trigger_paths_include.each { |p| lines << "      - #{yaml_quote(p)}" }
        end
        unless trigger_paths_exclude.empty?
          lines << "    paths-ignore:"
          trigger_paths_exclude.each { |p| lines << "      - #{yaml_quote(p)}" }
        end
      end
      lines << "  workflow_dispatch:"
      lines << ""
      lines << "concurrency:"
      lines << "  group: #{yaml_quote("#{service_name}-image-${{ github.ref }}")}"
      lines << "  cancel-in-progress: false"
      lines << ""
      lines << "jobs:"
      lines << "  build-and-push:"
      lines << "    runs-on: ubuntu-latest"
      lines << "    permissions:"
      lines << "      contents: read"
      lines << "    env:"
      lines << "      REGISTRY_HOST: #{yaml_quote(image_registry_host)}"
      lines << "      REGISTRY_NAME: #{yaml_quote(image_registry_name)}"
      lines << "      IMAGE_NAME: #{yaml_quote(image_name)}"
      lines << "      MAIN_BRANCH: #{yaml_quote(main_branch)}"
      lines << "      IS_MAIN: ${{ github.ref_name == #{gh_expr_quote(main_branch)} }}"
      lines << "    steps:"
      lines << "      - name: Checkout"
      lines << "        uses: actions/checkout@v4"

      append_runtime_setup(lines, project_type, build_enabled)
      append_build_step(lines, build_enabled, build_command, build_workdir, build_tool)

      lines << "      - name: Setup doctl"
      lines << "        uses: digitalocean/action-doctl@v2"
      lines << "        with:"
      lines << "          token: ${{ secrets.DIGITALOCEAN_ACCESS_TOKEN }}"
      lines << ""
      lines << "      - name: Docker Login (DOCR)"
      lines << "        run: doctl registry login"
      lines << ""
      lines << "      - name: Setup QEMU"
      lines << "        uses: docker/setup-qemu-action@v3"
      lines << ""
      lines << "      - name: Setup Buildx"
      lines << "        uses: docker/setup-buildx-action@v3"
      lines << ""
      lines << "      - name: Resolve Image Tags"
      lines << "        id: meta"
      lines << "        shell: bash"
      lines << "        run: |"
      lines << "          set -euo pipefail"
      lines << "          short_sha=\"${GITHUB_SHA::7}\""
      lines << "          safe_branch=\"$(echo \"${GITHUB_REF_NAME}\" | tr '[:upper:]' '[:lower:]' | sed -E 's#[^a-z0-9._-]+#-#g' | sed -E 's#^-+|-+$##g' | cut -c1-40)\""
      lines << "          main_templates=("
      main_tag_templates.each { |t| lines << "            #{bash_quote(t)}" }
      lines << "          )"
      lines << "          other_templates=("
      other_tag_templates.each { |t| lines << "            #{bash_quote(t)}" }
      lines << "          )"
      lines << "          selected_templates=()"
      lines << "          if [[ \"${IS_MAIN}\" == \"true\" ]]; then"
      lines << "            selected_templates=(\"${main_templates[@]}\")"
      lines << "          else"
      lines << "            selected_templates=(\"${other_templates[@]}\")"
      lines << "          fi"
      lines << "          tags=()"
      lines << "          for t in \"${selected_templates[@]}\"; do"
      lines << "            expanded=\"${t//\\$\\{SHORT_SHA\\}/${short_sha}}\""
      lines << "            expanded=\"${expanded//\\$\\{SAFE_BRANCH\\}/${safe_branch}}\""
      lines << "            expanded=\"${expanded//\\$\\{BRANCH\\}/${safe_branch}}\""
      lines << "            tags+=(\"${REGISTRY_HOST}/${REGISTRY_NAME}/${IMAGE_NAME}:${expanded}\")"
      lines << "          done"
      lines << "          if [[ \"${IS_MAIN}\" == \"true\" && #{bash_quote(latest_on_main.to_s)} == \"true\" ]]; then"
      lines << "            tags+=(\"${REGISTRY_HOST}/${REGISTRY_NAME}/${IMAGE_NAME}:latest\")"
      lines << "          fi"
      lines << "          declare -A seen=()"
      lines << "          unique_tags=()"
      lines << "          for tag in \"${tags[@]}\"; do"
      lines << "            if [[ -z \"${seen[$tag]+x}\" ]]; then"
      lines << "              unique_tags+=(\"${tag}\")"
      lines << "              seen[\"${tag}\"]=1"
      lines << "            fi"
      lines << "          done"
      lines << "          tags=(\"${unique_tags[@]}\")"
      lines << "          if [[ \"${#tags[@]}\" -eq 0 ]]; then"
      lines << "            echo \"No image tags resolved\""
      lines << "            exit 1"
      lines << "          fi"
      lines << "          {"
      lines << "            echo \"primary_tag=${tags[0]}\""
      lines << "            echo \"tags<<EOF\""
      lines << "            printf '%s\\n' \"${tags[@]}\""
      lines << "            echo \"EOF\""
      lines << "          } >> \"${GITHUB_OUTPUT}\""

      append_artifact_step(lines, artifact_enabled, artifact_copy, artifact_paths, docker_context)

      lines << ""
      lines << "      - name: Build and Push"
      lines << "        uses: docker/build-push-action@v6"
      lines << "        with:"
      lines << "          context: #{yaml_quote(docker_context)}"
      lines << "          file: #{yaml_quote(dockerfile)}"
      lines << "          push: true"
      lines << "          platforms: #{yaml_quote(docker_platform)}"
      unless blank?(docker_target)
        lines << "          target: #{yaml_quote(docker_target)}"
      end
      lines << "          tags: ${{ steps.meta.outputs.tags }}"
      unless docker_build_args.empty?
        lines << "          build-args: |"
        docker_build_args.each { |arg| lines << "            #{arg}" }
      end

      append_summary_step(lines, summary_enabled, summary_fields, docker_context, dockerfile)

      lines.join("\n") + "\n"
    end

    def append_runtime_setup(lines, project_type, build_enabled)
      return unless build_enabled

      case project_type
      when "java"
        lines << ""
        lines << "      - name: Setup Java"
        lines << "        uses: actions/setup-java@v4"
        lines << "        with:"
        lines << "          distribution: temurin"
        lines << "          java-version: '17'"
      when "vue"
        lines << ""
        lines << "      - name: Setup Node"
        lines << "        uses: actions/setup-node@v4"
        lines << "        with:"
        lines << "          node-version: '20'"
      when "python"
        lines << ""
        lines << "      - name: Setup Python"
        lines << "        uses: actions/setup-python@v5"
        lines << "        with:"
        lines << "          python-version: '3.11'"
      when "go"
        lines << ""
        lines << "      - name: Setup Go"
        lines << "        uses: actions/setup-go@v5"
        lines << "        with:"
        lines << "          go-version: '1.22'"
      end
    end

    def append_build_step(lines, build_enabled, build_command, build_workdir, build_tool)
      return unless build_enabled

      lines << ""
      lines << "      - name: Build Project (#{build_tool})"
      lines << "        shell: bash"
      lines << "        working-directory: #{yaml_quote(build_workdir)}"
      lines << "        run: |"
      lines << "          set -euo pipefail"
      build_command.each_line do |line|
        lines << "          #{line.chomp}"
      end
    end

    def append_artifact_step(lines, artifact_enabled, artifact_copy, artifact_paths, docker_context)
      return unless artifact_enabled && artifact_copy

      lines << ""
      lines << "      - name: Copy Build Artifacts Into Docker Context"
      lines << "        shell: bash"
      lines << "        run: |"
      lines << "          set -euo pipefail"
      lines << "          context_dir=#{bash_quote(docker_context)}"
      lines << "          artifact_patterns=("
      artifact_paths.each { |path| lines << "            #{bash_quote(path)}" }
      lines << "          )"
      lines << "          if [[ ! -d \"${context_dir}\" ]]; then"
      lines << "            echo \"Docker context does not exist: ${context_dir}\""
      lines << "            exit 1"
      lines << "          fi"
      lines << "          output_dir=\"${context_dir%/}/.ci-artifacts\""
      lines << "          rm -rf \"${output_dir}\""
      lines << "          mkdir -p \"${output_dir}\""
      lines << "          shopt -s nullglob globstar"
      lines << "          for pattern in \"${artifact_patterns[@]}\"; do"
      lines << "            matches=( ${pattern} )"
      lines << "            if [[ \"${#matches[@]}\" -eq 0 ]]; then"
      lines << "              echo \"No artifact matched pattern: ${pattern}\""
      lines << "              exit 1"
      lines << "            fi"
      lines << "            for path in \"${matches[@]}\"; do"
      lines << "              cp -R \"${path}\" \"${output_dir}/\""
      lines << "            done"
      lines << "          done"
    end

    def append_summary_step(lines, summary_enabled, summary_fields, docker_context, dockerfile)
      return unless summary_enabled

      include_branch = summary_fields.include?("branch")
      include_image = summary_fields.include?("image")
      include_tags = summary_fields.include?("tags")
      include_dockerfile = summary_fields.include?("dockerfile")
      include_result = summary_fields.include?("result")

      lines << ""
      lines << "      - name: Write Summary"
      lines << "        if: always()"
      lines << "        shell: bash"
      lines << "        run: |"
      lines << "          set -euo pipefail"
      lines << "          {"
      lines << "            echo \"## Image Push Summary\""
      lines << "            echo \"\""
      if include_branch || include_image || include_tags || include_dockerfile || include_result
        lines << "            echo \"| Key | Value |\""
        lines << "            echo \"| --- | --- |\""
      end
      lines << "            echo \"| Branch | ${GITHUB_REF_NAME} |\"" if include_branch
      lines << "            echo \"| Image | ${REGISTRY_HOST}/${REGISTRY_NAME}/${IMAGE_NAME} |\"" if include_image
      lines << "            echo \"| Primary Tag | \\`${{ steps.meta.outputs.primary_tag }}\\` |\"" if include_tags
      if include_dockerfile
        lines << "            echo \"| Dockerfile | #{dockerfile} |\""
        lines << "            echo \"| Context | #{docker_context} |\""
      end
      lines << "            echo \"| Result | ${{ job.status }} |\"" if include_result
      if include_tags
        lines << "            echo \"\""
        lines << "            echo \"### Resolved Tags\""
        lines << "            echo \"\""
        lines << "            echo '```text'"
        lines << "            echo \"${{ steps.meta.outputs.tags }}\""
        lines << "            echo '```'"
      end
      lines << "          } >> \"${GITHUB_STEP_SUMMARY}\""
    end

    def derive_trigger_branches(config)
      include_list = as_array(config.dig("trigger", "branches", "include"))
      return include_list unless include_list.empty?

      main_branch = config.dig("trigger", "branches", "main")
      build_others = config.dig("trigger", "branches", "build_others") == true
      return ["**"] if build_others

      [main_branch]
    end

    def as_array(value)
      value.is_a?(Array) ? value : []
    end

    def blank?(value)
      value.nil? || value.to_s.strip.empty?
    end

    def normalize_path(path)
      value = path.to_s.strip
      return "." if value.empty? || value == "./"

      value = value.sub(%r{\A\./}, "")
      value.empty? ? "." : value
    end

    def join_service_path(service_path, path)
      path_value = normalize_path(path)
      return path_value if path_value.start_with?("/")
      return path_value if service_path == "." || service_path.empty?
      return service_path if path_value == "."

      "#{service_path}/#{path_value}".gsub(%r{/+}, "/")
    end

    def yaml_quote(value)
      "'" + value.to_s.gsub("'", "''") + "'"
    end

    def gh_expr_quote(value)
      "'" + value.to_s.gsub("'", "''") + "'"
    end

    def bash_quote(value)
      "'" + value.to_s.gsub("'", %q('"'"')) + "'"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  GithubWorkflowSkill::RenderWorkflow.run(ARGV)
end
