require "json"
require "fileutils"

# O executável versionado e os dados persistentes têm ciclos de vida distintos.
module AppPaths
  APP_ID = "SESuiteWebViewer"

  def self.install_root(executable = ENV["OCRAN_EXECUTABLE"])
    return unless executable
    version_dir = File.dirname(File.expand_path(executable))
    versions = File.dirname(version_dir)
    return unless File.basename(versions) == "versions"
    root = File.dirname(versions)
    marker = File.join(root, "installation.json")
    return unless File.file?(marker) && JSON.parse(File.read(marker))["app_id"] == APP_ID
    root
  rescue JSON::ParserError, SystemCallError
    nil
  end

  def self.base_dir(source, executable = ENV["OCRAN_EXECUTABLE"])
    install_root(executable) || (executable ? File.dirname(File.expand_path(executable)) : source)
  end

  def self.registry_allowed?
    root = install_root
    !root || JSON.parse(File.read(File.join(root, "installation.json")))["registry"] == true
  end

  def self.seed_config(source, destination)
    target = File.join(destination, "config.json")
    FileUtils.cp(File.join(source, "config.json"), target) unless File.exist?(target)
  end
end
