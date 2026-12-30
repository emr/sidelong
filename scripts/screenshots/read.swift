// Prints the text in a picture, so that run.sh can tell whether a card is missing.
import Foundation
import Vision

let request = VNRecognizeTextRequest()
request.usesLanguageCorrection = false
try VNImageRequestHandler(url: URL(fileURLWithPath: CommandLine.arguments[1])).perform([request])
for line in request.results ?? [] { print(line.topCandidates(1).first?.string ?? "") }
