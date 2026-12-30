// swift demo/Exposure.swift
import Foundation

struct Observation: Decodable {
    let id: String
    let target: String
    let frames: Int
    let seconds: Int

    var duration: Int { frames * seconds }
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let data = try Data(contentsOf: folder.appendingPathComponent("observations.json"))
let records = try JSONDecoder().decode([Observation].self, from: data)
let total = records.reduce(0) { $0 + $1.duration }

for record in records {
    print("\(record.id)  \(record.target)  ·  \(record.duration / 60) 分钟")
}
print("总曝光 \(total / 60) 分 \(total % 60) 秒")
