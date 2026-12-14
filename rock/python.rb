require 'open3'
require 'rubygems'

# Delegate to autoproj if it supports venvs itself
if Autoproj::Python.respond_to?(:venv_enabled?)
    require File.join(__dir__, 'python_autoproj')
    return
end

# Usage:
# In init.rb
#      Rock.setup_python_configuration_options()
# Note, that the setup is done in / part of the rock-core package set
#
# In lib.autobuild
#      cmake_package 'tools/yourpackage' do |pkg|
#          Rock.activate_python_path(pkg)
#      end
#
# Assumptions:
#     0. a python installation must be available
#     1. only a single python version is set in the configuration for all
#           packages  (vs. storing a configuration per package)
#     2. activation takes place through a single call to Rock.activate_python in
#               init.rb
#     3. per package the python path can be updated/activated based on
#              the existing configuration (default), or a custom binary
#              (however, no caching is done for that part)
#     4. version constraints are checked upon activation
module Rock
     # Get the python version for a given python executable
        # @return [String] The python version as <major>.<minor>
        def self.get_python_version(python_bin)
            unless File.exist?(python_bin)
                raise ArgumentError, "Autoproj::Python.get_python_version executable "\
                                     "'#{python_bin}' does not exist"
            end

            cmd = "#{python_bin} -c \"import sys;"\
                  "version=sys.version_info[:3]; "\
                  "print('{0}.{1}'.format(*version))\"".strip

            msg, status = Open3.capture2e(cmd)
            if status.success?
                msg.strip

            else
                raise "Autoproj::Python.get_python_version identification"\
                      " of python version for '#{python_bin}' failed: #{msg}"
            end
        end

        def self.get_pip_version(pip_bin)
            unless File.exist?(pip_bin)
                raise ArgumentError, "Autoproj::Python.get_pip_version executable "\
                                     "'#{pip_bin}' does not exist"
            end

            cmd = "#{pip_bin} --version"

            msg, status = Open3.capture2e(cmd)
            if status.success?
                msg.split(" ")[1]

            else
                raise "Autoproj::Python.get_pip_version identification"\
                      " of pip version for '#{pip_bin}' failed: #{msg}"
            end
        end

        def self.validate_version(version, version_constraint)
            if version_constraint
                dependency = Gem::Dependency.new("python", version_constraint)
                dependency.match?("python", version)
            else
                true
            end
        end

        # Validate that a given python executable's version fulfills
        # a given version constraint
        # @param [String] python_bin the python executable
        # @param [String] version_constraint version constraint, e.g., <3.8, >= 3.7, 3.6
        # @return [String,Bool] Version and validation result, i.e.,
        #         True if binary fulfills the version constraint, false otherwise
        def self.validate_python_version(python_bin, version_constraint)
            version = get_python_version(python_bin)
            [version, validate_version(version, version_constraint)]
        end

        # Find python given a version constraint
        # @return [String,String] path to python executable and python version
        def self.find_python(ws: Autoproj.workspace,
            version: ws.config.get("python_version", nil))
            finders = [
                -> { Autobuild.programs["python"] },
                -> { Autobuild.find_in_path("python3") },
                -> { Autobuild.find_in_path("python") }
            ]

            finders.each do |finder|
                if (python_bin = finder.call)
                    python_version, valid = validate_python_version(python_bin, version)
                    return python_bin, python_version if valid
                end
            end
            raise "Autoproj::Python.find_python_bin: failed to find python" \
                  " for version '#{version}'"
        end

        # Get information about the python executable from autoproj config,
        # but ensure the version constraint matches
        #
        # @return [String, String] Return path and version if the constraints
        #      are fulfilled nil otherwise

        def self.get_python_from_config(ws: Autoproj.workspace, version: nil)
            config_bin = ws.config.get("python_executable", nil)
            return unless config_bin

            config_version = ws.config.get("python_version", nil)
            config_version ||= get_python_version(config_bin)

            # If a version constraint is given, ensure fulfillment
            if validate_version(config_version, version)
                [config_bin, config_version]
            else
                raise "python_executable in autoproj config with " \
                      "version '#{config_version}' does not match "\
                      "version constraints '#{version}'"
            end
        end

        def self.get_python_from_bootstrap(ws: Autoproj.workspace, version: nil)
            if ws.config.get("USE_PYTHON_VENV") == true then
                config_bin = ws.config.get("PYTHON_VENV_INIT_EXECUTABLE", nil)
                return unless config_bin

                config_version = ws.config.get("python_version", nil)
                config_version ||= get_python_version(config_bin)

                # If a version constraint is given, ensure fulfillment
                if validate_version(config_version, version)
                    [config_bin, config_version]
                else
                    raise "python_executable in autoproj config with " \
                          "version '#{config_version}' does not match "\
                          "version constraints '#{version}'"
                end
            else
                get_python_from_config(ws, version)
            end
        end

        def self.custom_resolve_python(bin: nil,
            version: nil)
            version, valid = validate_python_version(bin, version)
            if valid
                [bin, version]
            else
                raise "Autoproj::Python.resolve_python: requested python"\
                      "executable '#{bin}' does not satisfy version"\
                      "constraints '#{version}'"
            end
        end

        def self.auto_resolve_python(ws: Autoproj.workspace,
            version: nil)
            version_constraint = version
            resolvers = [
                -> { get_python_from_config(ws: ws, version: version_constraint) },
                -> { get_python_from_bootstrap(ws: ws, version: version_constraint) },
                -> { find_python(ws: ws, version: version_constraint) }
            ]

            bin = nil
            resolvers.each do |resolver|
                bin, version = resolver.call
                if bin && File.exist?(bin) && version
                    Autoproj.debug "Autoproj::Python.resolve_python: " \
                                   "found python '#{bin}' version '#{version}'"
                    break
                end
            rescue RuntimeError => e
                Autoproj.debug "Autoproj::Python.resolve_python: " \
                               "resolver failed: #{e}"
            end

            unless bin
                msg = "Autoproj::Python.resolve_python: " \
                      "failed to find a python executable"
                if version_constraint
                    msg += " satisfying version constraint '#{version_constraint}'"
                end
                raise msg
            end
            [bin, version]
        end

        # Resolve the python executable according to a given version constraint
        # @param [Autoproj.workspace] ws Autoproj workspace
        # @param [String] bin Path to the python executable that shall be used,
        #   first fallback is the python_executable set in Autoproj's configuration,
        #   second fallback is a full search
        # @param [String] version version constraint
        # @return [String,String] python path and python version
        def self.resolve_python(ws: Autoproj.workspace,
            bin: nil,
            version: nil)
            if bin
                custom_resolve_python(bin: bin, version: version)
            else
                auto_resolve_python(ws: ws, version: version)
            end
        end

        ###############   Added feature venv
        def self.disable_venv(prefix_dir)
            venv_path = File.join(prefix_dir, "install", "venv")
            if File.exist?(venv_path)
                FileUtils.rm_r venv_path
                ws.config.delete("PYTHON_VENV_FOLDER")
            end
        end

        def self.create_venv(prefix_dir)
            #python_path = File.join(shim_path, 'python')
            # TODO make venv-path configurable

            python_executable = get_python_from_config.first
            Autobuild::Subprocess.run "config", "create_venv", python_executable, "-m", "venv", File.join(prefix_dir, "install", "venv"), "--system-site-packages"
        end
        
        # Activate configuration for python in the autoproj configuration
        # @return [String,String] python path and python version
        def self.activate_python_venv(ws: Autoproj.workspace,
                                 bin: nil,
                                 version: nil)
            bin, version = resolve_python(ws: ws, bin: bin, version: version)
            ws.config.set('python_executable', bin, true)
            ws.config.set('python_version', version, true)
    
            ws.osdep_suffixes << "python#{$1}" if version =~ /^([0-9]+)\./
            
            rewrite_python_shims(bin, ws.root_dir)
            Autoproj.env_add "VIRTUAL_ENV_DISABLE_PROMPT", "1"
            Autoproj.env.source_after File.join(ws.root_dir, "install", "venv", "bin", "activate")

            [File.join(ws.root_dir, "install", "venv", "bin", "python"), version]
        end

        #### end of venv additions
        
        
        def self.remove_python_shims(prefix_dir)
            shim_path = File.join(prefix_dir, "bin", "python")
            FileUtils.rm shim_path if File.exist?(shim_path)
        end

        def self.remove_pip_shims(prefix_dir)
            shim_path = File.join(prefix_dir, "bin", "pip")
            FileUtils.rm shim_path if File.exist?(shim_path)
        end

        def self.rewrite_python_shims(python_executable, prefix_dir)
            shim_path = File.join(prefix_dir, "bin")
            unless File.exist?(shim_path)
                FileUtils.mkdir_p shim_path
                Autoproj.warn "Autoproj::Python.rewrite_python_shims: creating "\
                              "#{shim_path} - "\
                              "are you operating on a valid autoproj workspace?"
            end

            python_path = File.join(shim_path, "python")
            File.open(python_path, "w") do |io|
                io.puts "#! /bin/sh"
                io.puts "exec #{python_executable} \"$@\""
            end
            FileUtils.chmod 0o755, python_path
            python_path
        end

        def self.rewrite_pip_shims(python_executable, prefix_dir)
            shim_path = File.join(prefix_dir, "bin")
            unless File.exist?(shim_path)
                FileUtils.mkdir_p shim_path
                Autoproj.warn "Autoproj::Python.rewrite_pip_shims: creating "\
                              "#{shim_path} - "\
                              "are you operating on a valid autoproj workspace?"
            end
            pip_path = File.join(shim_path, "pip")
            File.open(pip_path, "w") do |io|
                io.puts "#! /bin/sh"
                io.puts "exec #{python_executable} -m pip \"$@\""
            end
            FileUtils.chmod 0o755, pip_path
            pip_path
        end

        # Activate configuration for python in the autoproj configuration
        # @return [String,String] python path and python version
        def self.activate_python(ws: Autoproj.workspace,
            bin: nil,
            version: nil)
            bin, version = resolve_python(ws: ws, bin: bin, version: version)
            ws.config.set("python_executable", bin, true)
            ws.config.set("python_version", version, true)

            ws.osdep_suffixes << "python#{$1}" if version =~ /^([0-9]+)\./

            rewrite_python_shims(bin, ws.dot_autoproj_dir)
            rewrite_pip_shims(bin, ws.dot_autoproj_dir)
            [bin, version]
        end

        def self.deactivate_python(ws: Autoproj.workspace)
            remove_python_shims(ws.dot_autoproj_dir)
            remove_pip_shims(ws.dot_autoproj_dir)
            ws.config.reset("python_executable")
            ws.config.reset("python_version")
        end

        # Allow to update the PYTHONPATH for package if autoproj configuration
        # USE_PYTHON is set to true.
        # Then tries to guess the python binary from Autobuild.programs['python']
        # and system's default setting
        # @param [Autobuild::Package] pkg
        # @param [Autoproj.workspace] ws Autoproj workspace
        # @param [String] bin Path to a custom python version
        # @param [String] version version constraint for python executable
        # @return tuple of [executable, version, site-packages path] if set,
        #    otherwise nil
        def self.activate_python_path(pkg,
            ws: Autoproj.workspace,
            bin: nil,
            version: nil)
            return unless ws.config.get("USE_PYTHON", nil)

            bin, version = resolve_python(ws: ws, bin: bin, version: version)
            path = File.join(pkg.prefix, "lib",
                             "python#{version}", "site-packages")
            pkg.env_add_path "PYTHONPATH", path

            [bin, version, path]
        end

        def self.assert_python_activated(ws: Autoproj.workspace)
            return true if ws.config.get("USE_PYTHON")

            raise ConfigError,
                  "Your current package selection requires the use of python," \
                  " but this is either unspecified or has been denied,"\
                  " see setting of USE_PYTHON in your workspace configuration." \
                  " Either remove all packages depending on pip packages " \
                  " from the workspace layout (manifest) or " \
                  " call 'autoproj reconfigure' to change the setting."
        end

        # Whether pip refuses to install into the interpreter's (user) site (PEP 668)
        def self.externally_managed?(python_bin)
            return false if python_bin.to_s.empty?

            code = "import os, sysconfig; print(os.path.isfile(os.path.join(" \
                   "sysconfig.get_path('stdlib'), 'EXTERNALLY-MANAGED')))"
            out, status = Open3.capture2e(python_bin.to_s, "-c", code)
            status.success? && out.strip == "True"
        rescue SystemCallError
            false
        end

        def self.setup_python_configuration_options(ws: Autoproj.workspace)
            ws.config.declare "USE_PYTHON", "boolean",
                              default: "no",
                              doc: ["Do you want to activate python?"]

            if ws.config.get("USE_PYTHON")
                unless ws.config.has_value_for?("python_executable")
                    remove_python_shims(ws.dot_autoproj_dir)
                    remove_pip_shims(ws.dot_autoproj_dir)
                    python_bin, = auto_resolve_python(ws: ws)
                end

                ws.config.declare "python_executable", "string",
                                  default: python_bin.to_s,
                                  doc: ["Select the path to the python executable"]
                os_names, os_versions = Autoproj.workspace.operating_system
                venv_default = externally_managed?(ws.config.get("python_executable"))
                ws.config.declare "USE_PYTHON_VENV", "boolean",
                                  default: venv_default.to_s,
                                  doc: ["Use Python venv?",
                                        "Required if the interpreter is externally managed " \
                                        "(PEP 668), e.g. on Ubuntu 24.04+"]

                ws.config.declare "PYTHON_UPGRADE_PIP", "boolean",
                                  default: "#{os_names.include?('ubuntu') && os_versions.include?('20.04')}",
                                  doc: ["Upgrade pip version? (required before Ubuntu 22.04)"]

                if ws.config.get("USE_PYTHON_VENV")  
                    remove_python_shims(ws.dot_autoproj_dir)
                    remove_pip_shims(ws.dot_autoproj_dir)
                    activate_python_venv(ws: ws)
                    ws.env.add "PATH", File.join(ws.root_dir, "install", "venv", "bin")
                    # tell autoproj/autobuild where the venv is
                    ws.env.set "PYTHONUSERBASE", File.join(ws.root_dir, "install", "venv")
                    ws.env.set "AUTOPROJ_PYTHONUSERBASE", File.join(ws.root_dir, "install", "venv")
                else
                    activate_python(ws: ws)
                end
            else
                deactivate_python(ws: ws)
            end
        end

        def self.check_init_venv(ws: Autoproj.workspace)
            # create the actual venv, if not created before
            return unless ws.config.get("USE_PYTHON_VENV")
            unless ws.config.has_value_for?("PYTHON_VENV_FOLDER") && File.exist?(File.join(ws.root_dir, "install", "venv")) then
                puts "creating python venv in " + ws.root_dir
                ws.install_os_packages(["python-venv"])
                create_venv(ws.root_dir)

                venv_folder = File.join(ws.root_dir, "install", "venv")
                ws.config.set("PYTHON_VENV_FOLDER", venv_folder)

                # switch python_executable
                python_executable_init = get_python_from_config.first
                python_executable_basename = File.basename(python_executable_init)
                python_executable_venv = File.join(venv_folder, "bin", python_executable_basename)
                ws.config.set("python_executable", python_executable_venv)
                ws.config.set("PYTHON_VENV_INIT_EXECUTABLE", python_executable_init)
            end
        end
end
