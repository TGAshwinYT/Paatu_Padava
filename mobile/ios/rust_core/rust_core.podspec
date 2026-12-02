Pod::Spec.new do |s|
  s.name             = 'rust_core'
  s.version          = '0.1.0'
  s.summary          = 'Prebuilt Rust fuzzy search engine XCFramework for Paatu Padava.'
  s.description      = 'Links librust_core static XCFramework into iOS Runner so DynamicLibrary.process() resolves FRB symbols.'
  s.homepage         = 'https://github.com/TGAshwinYT/Paatu_Padava'
  s.license          = { :type => 'MIT' }
  s.author           = { 'Paatu Padava' => 'dev@paatupadava.local' }
  s.source           = { :path => '.' }
  s.platform         = :ios, '15.0'
  s.vendored_frameworks = 'rust_core.xcframework'
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -Wl,-u,_frb_get_rust_content_hash -Wl,-u,_frb_pde_ffi_dispatcher_primary -Wl,-u,_frb_pde_ffi_dispatcher_sync'
  }
end
