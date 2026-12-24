# Rebuilds ScreenToTV.xcodeproj. Only needed after adding files. gem install xcodeproj
require 'xcodeproj'
root = File.expand_path('..', __dir__)
proj = Xcodeproj::Project.new(File.join(root, 'ScreenToTV.xcodeproj'))
config = proj.new_file('Config.xcconfig')
app = proj.new_target(:application, 'Castaway', :ios, '16.4', nil, :swift)
%w[App StreamCore Video Shared TV].each do |dir|
  group = proj.main_group.find_subpath(dir, true); group.set_source_tree('<group>'); group.set_path(dir)
  Dir[File.join(root, dir, '*')].sort.each do |f|
    ref = group.new_file(File.basename(f))
    app.source_build_phase.add_file_reference(ref) if f.end_with?('.swift')
    app.resources_build_phase.add_file_reference(ref) if f.end_with?('.html', '.xcassets')
  end
end
%w[TVs PhotoFollower PhotoLink FilmPlayer].each { |f| app.source_build_phase.add_file_reference(proj.main_group.new_file("../mac/app/#{f}.swift")) } # shared with the Mac app
app.add_system_framework(%w[VideoToolbox CoreMedia CoreVideo SafariServices])
# Google Photos in Safari: the Mac's extension, with a few files of its own
safari = proj.new_target(:app_extension, 'SafariLink', :ios, '16.4', nil, :swift)
group = proj.main_group.find_subpath('SafariLink', true); group.set_source_tree('<group>'); group.set_path('SafariLink')
safari.source_build_phase.add_file_reference(group.new_file('SafariHandler.swift'))
scripts = %w[manifest.json worker.js page.js status.html status.js].map { |f| group.new_file(f) } +
  %w[background.js read.js watch.js hold.js player.js icons].map { |f| proj.main_group.new_file("../mac/extension/#{f}") }
scripts.each { |f| safari.resources_build_phase.add_file_reference(f) }
app.add_dependency(safari)
embed = app.new_copy_files_build_phase('Embed Foundation Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
embed.add_file_reference(safari.product_reference).settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
proj.build_configurations.each { |c| c.base_configuration_reference = config }
{ app => ['$(APP_ID)', 'App/Info.plist'], safari => ['$(APP_ID).SafariLink', 'SafariLink/Info.plist'] }.each do |t, (id, plist)|
  t.build_configurations.each do |c|
    c.build_settings.merge!('PRODUCT_BUNDLE_IDENTIFIER' => id, 'INFOPLIST_FILE' => plist, 'GENERATE_INFOPLIST_FILE' => 'NO',
      'CODE_SIGN_STYLE' => 'Automatic', 'SWIFT_VERSION' => '5.0', 'TARGETED_DEVICE_FAMILY' => '1,2',
      'MARKETING_VERSION' => '0.6', 'CURRENT_PROJECT_VERSION' => '6', 'PRODUCT_NAME' => '$(TARGET_NAME)', 'IPHONEOS_DEPLOYMENT_TARGET' => '16.4')
    c.build_settings.delete('CODE_SIGN_IDENTITY[sdk=iphoneos*]')
    c.build_settings.delete('ASSETCATALOG_COMPILER_APPICON_NAME')
    c.build_settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon' if t == app
    c.build_settings.delete('ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME')
  end
end
proj.save
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, nil)
scheme.save_as(proj.path, 'Castaway', true)
