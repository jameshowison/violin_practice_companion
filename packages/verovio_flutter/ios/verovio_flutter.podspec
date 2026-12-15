# Vendored change (../CHANGELOG.md): the prebuilt xcframework is not
# committed; fetch_framework.sh puts upstream's 0.3.1 copy in place on the
# first `pod install`.
unless File.directory?(File.join(__dir__, 'Frameworks', 'VerovioFFI.xcframework'))
  system('bash', File.join(__dir__, 'fetch_framework.sh')) or
    raise 'verovio_flutter: could not fetch VerovioFFI.xcframework'
end

Pod::Spec.new do |s|
  s.name             = 'verovio_flutter'
  s.version          = '0.0.1'
  s.summary          = 'Verovio FFI plugin for Flutter.'
  s.homepage         = 'https://www.verovio.org'
  s.license          = { :type => 'LGPL-3.0', :file => '../LICENSE' }
  s.author           = { 'verovio_flutter' => 'noreply@example.com' }
  s.platform         = :ios, '13.0'
  s.source           = { :path => '.' }
  s.source_files        = 'Classes/**/*', '../src/verovio_ffi.h'
  s.public_header_files = 'Classes/**/*.h'
  s.vendored_frameworks = 'Frameworks/VerovioFFI.xcframework'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++20',
    'CLANG_CXX_LIBRARY' => 'libc++',
  }
  s.dependency 'Flutter'
  s.swift_version = '5.0'
end
