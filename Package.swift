// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "prayer-times",
  products: [.library(name: "QuranGalleryPrayerTimes", targets: ["QuranGalleryPrayerTimes"])],
  targets: [.target(name: "QuranGalleryPrayerTimes", path: "drop-in", sources: ["PrayerTimes.swift"])]
)
