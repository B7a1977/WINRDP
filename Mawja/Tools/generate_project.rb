#!/usr/bin/env ruby
# Regenerates Mawja.xcodeproj from the folder contents. Only needed after adding or removing
# files outside Xcode:  gem install xcodeproj && ruby Tools/generate_project.rb
require 'xcodeproj'
require 'fileutils'

ROOT = File.expand_path('..', __dir__)
PATH = File.join(ROOT, 'Mawja.xcodeproj')
BUNDLE = 'app.mawja.editor'

FileUtils.rm_rf(PATH)
project = Xcodeproj::Project.new(PATH, false, 56)
project.root_object.attributes['LastUpgradeCheck'] = '1600'
project.root_object.development_region = 'en'
project.root_object.known_regions = %w[en ar Base]

app = project.new_target(:application, 'Mawja', :ios, '16.0', nil, :swift)
tests = project.new_target(:unit_test_bundle, 'MawjaTests', :ios, '16.0', nil, :swift)
ui = project.new_target(:ui_test_bundle, 'MawjaUITests', :ios, '16.0', nil, :swift)

def add_folder(project, parent, dir, target)
  Dir.children(dir).sort.each do |name|
    next if name.start_with?('.') || name.end_with?('.lproj')
    path = File.join(dir, name)
    if File.directory?(path) && !name.end_with?('.xcassets')
      add_folder(project, parent.new_group(name, name), path, target)
    else
      ref = parent.new_reference(name)
      case name
      when /\.swift$/ then target.add_file_references([ref])
      when 'Info.plist' then nil
      else target.resources_build_phase.add_file_reference(ref)
      end
    end
  end
end

app_group = project.main_group.new_group('App', 'App')
add_folder(project, app_group, File.join(ROOT, 'App'), app)
add_folder(project, project.main_group.new_group('AppTests', 'AppTests'), File.join(ROOT, 'AppTests'), tests)
add_folder(project, project.main_group.new_group('AppUITests', 'AppUITests'), File.join(ROOT, 'AppUITests'), ui)

resources = app_group.children.find { |c| c.display_name == 'Resources' }
%w[Localizable.strings InfoPlist.strings].each do |file|
  group = resources.new_variant_group(file)
  %w[en ar].each do |lang|
    ref = group.new_reference("#{lang}.lproj/#{file}")
    ref.name = lang
  end
  app.resources_build_phase.add_file_reference(group)
end

package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = 'Packages/MawjaCore'
project.root_object.package_references << package
link = lambda do |target, product|
  dep = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
  dep.product_name = product
  target.package_product_dependencies << dep
  file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
  file.product_ref = dep
  target.frameworks_build_phase.files << file
end
%w[MawjaCore MawjaMedia].each { |p| link.call(app, p) }

[tests, ui].each { |t| t.add_dependency(app) }

project.build_configurations.each do |c|
  c.build_settings.merge!(
    'IPHONEOS_DEPLOYMENT_TARGET' => '16.0', 'SWIFT_VERSION' => '5.0', 'MARKETING_VERSION' => '1.0.0',
    'CURRENT_PROJECT_VERSION' => '1', 'TARGETED_DEVICE_FAMILY' => '1', 'CODE_SIGN_STYLE' => 'Automatic',
    'ENABLE_USER_SCRIPT_SANDBOXING' => 'YES'
  )
end
app.build_configurations.each do |c|
  c.build_settings.merge!(
    'PRODUCT_BUNDLE_IDENTIFIER' => BUNDLE, 'PRODUCT_NAME' => 'Mawja', 'INFOPLIST_FILE' => 'App/Resources/Info.plist',
    'GENERATE_INFOPLIST_FILE' => 'NO', 'ASSETCATALOG_COMPILER_APPICON_NAME' => 'AppIcon',
    'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME' => 'AccentColor', 'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks']
  )
end
tests.build_configurations.each do |c|
  c.build_settings.merge!('PRODUCT_BUNDLE_IDENTIFIER' => "#{BUNDLE}.tests", 'GENERATE_INFOPLIST_FILE' => 'YES',
                          'TEST_HOST' => '$(BUILT_PRODUCTS_DIR)/Mawja.app/Mawja', 'BUNDLE_LOADER' => '$(TEST_HOST)')
end
ui.build_configurations.each do |c|
  c.build_settings.merge!('PRODUCT_BUNDLE_IDENTIFIER' => "#{BUNDLE}.uitests", 'GENERATE_INFOPLIST_FILE' => 'YES', 'TEST_TARGET_NAME' => 'Mawja')
end
project.root_object.attributes['TargetAttributes'] = { tests.uuid => { 'TestTargetID' => app.uuid }, ui.uuid => { 'TestTargetID' => app.uuid } }
project.save

scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, tests)
scheme.add_test_target(ui)
# Audio code needs the optimizer to run in real time, so Run uses the Release configuration.
scheme.launch_action.build_configuration = 'Release'
scheme.save_as(PATH, 'Mawja', true)
puts "#{PATH}: #{app.source_build_phase.files.count} sources, #{app.resources_build_phase.files.count} resources"
