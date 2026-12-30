# The prebuilt framework at this repo's tag, for apps that use CocoaPods, such as Flutter and React Native apps.
Pod::Spec.new do |s|
  s.name                = 'VideoSDKMediaEffects'
  s.version             = '1.0.0-beta.3'
  s.summary             = 'Video and audio effects for VideoSDK apps: frames in, frames out.'
  s.homepage            = 'https://github.com/videosdk-live/ios-media-effects'
  s.license             = { :type => 'Proprietary', :text => 'Copyright Zujo Tech Pvt Ltd.' }
  s.author              = { 'Zujo Tech Pvt Ltd.' => 'support@zujo.io' }
  s.source              = { :git => 'https://github.com/videosdk-live/ios-media-effects.git', :tag => s.version.to_s }
  s.platform            = :ios, '15.0'
  s.swift_version       = '5.9'
  s.vendored_frameworks = 'Sources/VideoSDKMediaEffects.xcframework'
end
