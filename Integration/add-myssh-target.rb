require 'xcodeproj'
project_path, bridge_path = ARGV
project = Xcodeproj::Project.open(project_path)
target = project.targets.find { |t| t.name == 'a-Shell' }
abort 'full app target missing' unless target
group = project.main_group.new_group('MySSHBridge', bridge_path)
Dir.glob(File.join(File.dirname(project_path), bridge_path, '*.swift')).sort.each do |file|
  ref = group.new_file(File.basename(file))
  target.source_build_phase.add_file_reference(ref)
end
license = group.new_file('a-Shell-LICENSE.txt')
target.resources_build_phase.add_file_reference(license)
pkg = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
pkg.repositoryURL = 'https://github.com/orlandos-nl/Citadel'
pkg.requirement = { 'kind' => 'exactVersion', 'version' => '0.12.1' }
project.root_object.package_references << pkg
dep = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
dep.package = pkg
dep.product_name = 'Citadel'
target.package_product_dependencies << dep
link = project.new(Xcodeproj::Project::Object::PBXBuildFile)
link.product_ref = dep
target.frameworks_build_phase.files << link
target.build_configurations.each do |config|
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
end
project.save
puts "Hybrid full target: #{target.source_build_phase.files.count} source entries"
