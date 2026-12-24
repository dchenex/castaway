# Rebuilds ScreenToTV.xcodeproj. Only needed after adding files. gem install xcodeproj
require 'xcodeproj'
root = File.expand_path('..', __dir__)
proj = Xcodeproj::Project.new(File.join(root, 'ScreenToTV.xcodeproj'))
config = proj.new_file('Config.xcconfig')
app = proj.new_target(:application, 'ScreenToTV', :ios, '16.0', nil, :swift)
ext = proj.new_target(:app_extension, 'Broadcast', :ios, '16.0', nil, :swift)
share = proj.new_target(:app_extension, 'Share', :ios, '16.0', nil, :swift)
files = lambda do |dir, targets|
  group = proj.main_group.find_subpath(dir, true); group.set_source_tree('<group>'); group.set_path(dir)
  Dir[File.join(root, dir, '*')].sort.each do |f|
    ref = group.new_file(File.basename(f))
    targets.each { |t| t.source_build_phase.add_file_reference(ref) } if f.end_with?('.swift')
    targets.each { |t| t.resources_build_phase.add_file_reference(ref) } if f.end_with?('.html', '.xcassets')
  end
end
files.('App', [app]); files.('Broadcast', [ext]); files.('Share', [share])
files.('StreamCore', [app, ext]); files.('Video', [app, ext]); files.('Shared', [app, ext, share])
files.('TV', [app, ext])
lg = proj.main_group.new_file('../mac/app/TVs.swift') # shared with the Mac app
[app, ext].each { |t| t.source_build_phase.add_file_reference(lg) }
ext.add_system_framework(%w[ReplayKit VideoToolbox CoreMedia CoreVideo])
app.add_system_framework(%w[ReplayKit VideoToolbox CoreMedia CoreVideo])
# Google Photos in Safari: the Mac's extension, with a few files of its own
safari = proj.new_target(:app_extension, 'SafariLink', :ios, '16.4', nil, :swift)
group = proj.main_group.find_subpath('SafariLink', true); group.set_source_tree('<group>'); group.set_path('SafariLink')
safari.source_build_phase.add_file_reference(group.new_file('SafariHandler.swift'))
scripts = %w[manifest.json worker.js page.js].map { |f| group.new_file(f) } +
  %w[background.js read.js watch.js player.js icons].map { |f| proj.main_group.new_file("../mac/extension/#{f}") }
scripts.each { |f| safari.resources_build_phase.add_file_reference(f) }
%w[PhotoFollower PhotoLink FilmPlayer].each { |f| app.source_build_phase.add_file_reference(proj.main_group.new_file("../mac/app/#{f}.swift")) }
[ext, share, safari].each { |t| app.add_dependency(t) }
embed = app.new_copy_files_build_phase('Embed Foundation Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
[ext, share, safari].each { |t| embed.add_file_reference(t.product_reference).settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] } }
proj.build_configurations.each { |c| c.base_configuration_reference = config }
{ app => ['$(APP_ID)', 'App/Info.plist'], ext => ['$(APP_ID).Broadcast', 'Broadcast/Info.plist'],
  share => ['$(APP_ID).Share', 'Share/Info.plist'], safari => ['$(APP_ID).SafariLink', 'SafariLink/Info.plist'] }.each do |t, (id, plist)|
  t.build_configurations.each do |c|
    c.build_settings.merge!('PRODUCT_BUNDLE_IDENTIFIER' => id, 'INFOPLIST_FILE' => plist, 'GENERATE_INFOPLIST_FILE' => 'NO',
      'CODE_SIGN_ENTITLEMENTS' => 'Shared/Sharing.entitlements', 'CODE_SIGN_STYLE' => 'Automatic', 'SWIFT_VERSION' => '5.0',
      'TARGETED_DEVICE_FAMILY' => '1,2', 'MARKETING_VERSION' => '0.3', 'CURRENT_PROJECT_VERSION' => '3',
      'PRODUCT_NAME' => '$(TARGET_NAME)', 'IPHONEOS_DEPLOYMENT_TARGET' => '16.4')
    c.build_settings.delete('CODE_SIGN_IDENTITY[sdk=iphoneos*]')
    c.build_settings.delete('ASSETCATALOG_COMPILER_APPICON_NAME')
    c.build_settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon' if t == app
    c.build_settings.delete('ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME')
    c.build_settings.delete('CODE_SIGN_ENTITLEMENTS') if t == safari
    c.build_settings['APPLICATION_EXTENSION_API_ONLY'] = 'YES' if t == ext
  end
end
proj.save
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, nil)
scheme.save_as(proj.path, 'ScreenToTV', true)
