import Foundation
import UIKit
import Vision

enum ImageQuestionAnalyzer {
    static func classify(jpegData: Data) async throws -> ImageQuestionPolicyResult {
        let candidates = try await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: jpegData),
                  let cgImage = image.cgImage else {
                throw EventPhotoUploadError.invalidPhoto
            }

            let request = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage)
            try handler.perform([request])

            return (request.results ?? []).prefix(10).map {
                ImageClassificationCandidate(
                    identifier: $0.identifier,
                    confidence: $0.confidence
                )
            }
        }.value

        return ImageQuestionPolicy.evaluate(candidates)
    }
}
