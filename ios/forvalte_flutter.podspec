Pod::Spec.new do |s|
  s.name             = 'forvalte_flutter'
  s.version          = '1.0.0'
  s.summary          = 'Forvalte StoreKit 2 bridge'
  s.homepage         = 'https://forvalte.com'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = 'Ingreio'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
end
