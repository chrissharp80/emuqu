@testable import Emuqu
import XCTest

/// Focused checks of the engine's pure pieces: sensor preparation, the gap
/// rules, and the linear algebra every update rests on.
extension VO2EquationTests {
    // MARK: Speed jumps (section 4.6)

    func testHampelRemovesOneJumpAndLeavesItsNeighbors() {
        var states: [VO2SpeedState] = (0 ..< 21).map { .moving(1.3 + 0.02 * Double($0 % 3 - 1)) }
        states[10] = .moving(2.6)
        let cleaned = VO2StepBuilder.removingJumps(states, halfWidth: VO2StepBuilder.chipSmoothingHalfWidth)
        XCTAssertEqual(cleaned[10], .removed)
        for index in states.indices where index != 10 {
            XCTAssertEqual(cleaned[index], states[index], "step \(index)")
        }
        let smoothed = VO2StepBuilder.centredMeans(cleaned, halfWidth: VO2StepBuilder.chipSmoothingHalfWidth)
        XCTAssertNil(smoothed[10])
        XCTAssertEqual(smoothed[9] ?? 0, 1.3, accuracy: 0.02, "a removed step never reaches the good steps around it")
    }

    func testHampelLeavesStandingAndMissingStepsAlone() {
        var states: [VO2SpeedState] = Array(repeating: .moving(1.3), count: 15)
        states[3] = .standing
        states[4] = .missing
        let cleaned = VO2StepBuilder.removingJumps(states, halfWidth: VO2StepBuilder.chipSmoothingHalfWidth)
        XCTAssertEqual(cleaned, states)
    }

    // MARK: Grade (section 4.3)

    func testGradeLineFitAndItsStandardError() throws {
        let line = try XCTUnwrap(VO2Line.fit([(x: 0, y: 0), (x: 1, y: 1), (x: 2, y: 1)]))
        XCTAssertEqual(line.slope, 0.5, accuracy: 1e-12)
        XCTAssertEqual(line.slopeSE, 1 / 12.0.squareRoot(), accuracy: 1e-12)
        let exact = try XCTUnwrap(VO2Line.fit((0 ..< 9).map { (x: Double($0) * 6, y: Double($0) * 0.6) }))
        XCTAssertEqual(exact.slope, 0.1, accuracy: 1e-12)
        XCTAssertEqual(exact.slopeSE, 0, accuracy: 1e-9)
        XCTAssertNil(VO2Line.fit([(x: 0, y: 0), (x: 1, y: 1)]))
    }

    func testGradeStandardErrorAddsTheFloorForEachProfile() {
        let distances = (0 ..< 60).map { VO2StepDistance(meters: 6 * (Double($0) + 0.5), segment: 0) }
        let altitudes: [Double?] = (0 ..< 60).map { 0.6 * (Double($0) + 0.5) }
        let standing = Array(repeating: false, count: 60)
        for (profile, floor) in [(VO2RecordingProfile.native, 0.5), (VO2RecordingProfile.imported, 1.0)] {
            let grades = VO2GradeEstimator(profile: profile, distances: distances, altitudes: altitudes, standing: standing, removed: standing).grades()
            XCTAssertEqual(grades[2], .beforeFirstDistance, "under 25 m there is no grade yet")
            guard case let .measured(grade, sd) = grades[30] else { return XCTFail("Expected a measured grade, got \(grades[30])") }
            XCTAssertEqual(grade, 10, accuracy: 1e-9)
            XCTAssertEqual(sd, floor, accuracy: 1e-9, "σ_G = √(floor² + SE²) with SE 0")
        }
    }

    func testGradeWindowStopsAtARemovedSpeedStep() {
        let distances = (0 ..< 60).map { VO2StepDistance(meters: 6 * (Double($0) + 0.5), segment: 0) }
        let altitudes: [Double?] = (0 ..< 60).map { $0 < 30 ? 0.6 * (Double($0) + 0.5) : 500 }
        let removed = (0 ..< 60).map { $0 == 30 }
        let grades = VO2GradeEstimator(profile: .native, distances: distances, altitudes: altitudes, standing: Array(repeating: false, count: 60), removed: removed).grades()
        guard case let .measured(grade, _) = grades[27] else { return XCTFail("Expected a measured grade, got \(grades[27])") }
        XCTAssertEqual(grade, 10, accuracy: 1e-9, "the window stops at the removed step and never reaches the 500 m readings")
    }

    func testGradeWindowNeverCrossesARemovedStretch() {
        let distances = (0 ..< 60).map { VO2StepDistance(meters: 6 * (Double($0) + 0.5), segment: $0 < 30 ? 0 : 1) }
        let altitudes: [Double?] = (0 ..< 60).map { $0 < 30 ? 0.6 * (Double($0) + 0.5) : 500 }
        let none = Array(repeating: false, count: 60)
        let grades = VO2GradeEstimator(profile: .native, distances: distances, altitudes: altitudes, standing: none, removed: none).grades()
        guard case let .measured(grade, _) = grades[27] else { return XCTFail("Expected a measured grade, got \(grades[27])") }
        XCTAssertEqual(grade, 10, accuracy: 1e-9, "the jump to 500 m lies in the next segment and is never fitted")
    }

    func testNoisyAltitudeWidensTheWindowUntilTheGradeIsCertain() {
        let distances = (0 ..< 200).map { VO2StepDistance(meters: 6 * (Double($0) + 0.5), segment: 0) }
        let altitudes: [Double?] = (0 ..< 200).map { 0.6 * (Double($0) + 0.5) + ($0.isMultiple(of: 2) ? 1 : -1) }
        let none = Array(repeating: false, count: 200)
        let grades = VO2GradeEstimator(profile: .imported, distances: distances, altitudes: altitudes, standing: none, removed: none).grades()
        guard case let .measured(grade, sd) = grades[100] else { return XCTFail("Expected a measured grade, got \(grades[100])") }
        XCTAssertEqual(grade, 10, accuracy: 0.3, "the wider window still finds the 10 percent climb")
        XCTAssertLessThanOrEqual(sd, VO2GradeEstimator.doubtfulSD, "±1 m wobble is too much for 60 m, not for 120 m")
    }

    func testCleanAltitudeKeepsTheNarrowWindow() {
        let distances = (0 ..< 200).map { VO2StepDistance(meters: 6 * (Double($0) + 0.5), segment: 0) }
        let altitudes: [Double?] = (0 ..< 200).map { $0 < 100 ? 0 : 0.6 * (Double($0) - 99.5) }
        let none = Array(repeating: false, count: 200)
        let grades = VO2GradeEstimator(profile: .imported, distances: distances, altitudes: altitudes, standing: none, removed: none).grades()
        guard case let .measured(grade, _) = grades[110] else { return XCTFail("Expected a measured grade, got \(grades[110])") }
        XCTAssertEqual(grade, 10, accuracy: 1e-9, "60 m past the start of the climb, a certain 60 m window never reaches back to the flat")
    }

    func testWindowTooNoisyAtEveryWidthStaysDoubtful() {
        let distances = (0 ..< 200).map { VO2StepDistance(meters: 6 * (Double($0) + 0.5), segment: 0) }
        let altitudes: [Double?] = (0 ..< 200).map { $0.isMultiple(of: 2) ? 30 : -30 }
        let none = Array(repeating: false, count: 200)
        let grades = VO2GradeEstimator(profile: .imported, distances: distances, altitudes: altitudes, standing: none, removed: none).grades()
        guard case let .measured(_, sd) = grades[100] else { return XCTFail("Expected a measured grade, got \(grades[100])") }
        XCTAssertGreaterThan(sd, VO2GradeEstimator.doubtfulSD, "the widest window keeps its SD, so the step is still flagged")
    }

    // MARK: Walking or running (section 4.4)

    func testGaitChangeOfFiveSecondsDoesNotCountButTenSecondsDoes() {
        var speeds: [Double?] = Array(repeating: 1.2, count: 40)
        var cadence: [Double?] = Array(repeating: 110, count: 40)
        for index in [10, 20, 21] {
            speeds[index] = 1.9
            cadence[index] = 160
        }
        let gaits = VO2GaitClassifier(activity: .walk).classify(speeds: speeds, cadence: cadence)
        XCTAssertEqual(gaits[10], VO2GaitDecision(gait: .walk, isDoubtful: false), "one 5 s step does not count")
        XCTAssertEqual(gaits[20], VO2GaitDecision(gait: .run, isDoubtful: false), "a change that lasts 10 s applies from its first step")
        XCTAssertEqual(gaits[21], VO2GaitDecision(gait: .run, isDoubtful: false))
        XCTAssertEqual(gaits[22], VO2GaitDecision(gait: .walk, isDoubtful: false))
    }

    func testHikeAtWalkingSpeedWithHighCadenceUsesTheWalkingEquation() {
        let gaits = VO2GaitClassifier(activity: .hike).classify(speeds: Array(repeating: 1.2, count: 10), cadence: Array(repeating: 155, count: 10))
        XCTAssertTrue(gaits.allSatisfy { $0 == VO2GaitDecision(gait: .walk, isDoubtful: false) })
    }

    // MARK: Missing workload (section 4.6)

    private func gapPattern(_ present: [Bool]) -> [VO2MeasuredWorkload] {
        present.map { $0 ? .measured(.foot(speed: 1.3, grade: 5, gait: .walk), doubtful: false) : .missing }
    }

    func testGapOfTenSecondsCarriesTheLastValueWithoutDoubt() {
        let filled = VO2GapFiller(measured: gapPattern([true, true, false, false, true])).fill()
        for index in [2, 3] {
            XCTAssertEqual(filled[index], VO2FilledWorkload(workload: .foot(speed: 1.3, grade: 5, gait: .walk), isFilled: true, isDoubtful: false, restartsLag: false))
        }
        XCTAssertFalse(filled[4].isFilled)
    }

    func testGapOverTenSecondsIsDoubtfulThroughout() {
        let filled = VO2GapFiller(measured: gapPattern([true] + Array(repeating: false, count: 5) + [true])).fill()
        for index in 1 ... 5 {
            XCTAssertTrue(filled[index].isFilled, "step \(index)")
            XCTAssertTrue(filled[index].isDoubtful, "step \(index): every step of a gap over 10 s is doubtful")
        }
        XCTAssertFalse(filled[6].isDoubtful)
        XCTAssertFalse(filled[6].restartsLag)
    }

    func testRecordingThatStartsWithDataMissingHoldsTheLagStart() {
        let filled = VO2GapFiller(measured: gapPattern([false, false, true])).fill()
        for index in [0, 1] {
            XCTAssertEqual(filled[index], VO2FilledWorkload(workload: .lagStart, isFilled: true, isDoubtful: true, restartsLag: false))
        }
        XCTAssertFalse(filled[2].isDoubtful)
    }

    func testGapOfExactlyThreeMinutesDoesNotRestartTheLag() {
        let filled = VO2GapFiller(measured: gapPattern([true] + Array(repeating: false, count: 36) + [true])).fill()
        XCTAssertFalse(filled[37].restartsLag)
        XCTAssertFalse(filled[37].isDoubtful)
    }

    func testGapOverThreeMinutesRestartsTheLagAndDoubtsTheNextThreeMinutes() {
        let filled = VO2GapFiller(measured: gapPattern([true] + Array(repeating: false, count: 37) + Array(repeating: true, count: 40))).fill()
        XCTAssertTrue(filled[38].restartsLag)
        XCTAssertTrue((38 ..< 74).allSatisfy { filled[$0].isDoubtful }, "the first 3 minutes after the data return")
        XCTAssertFalse(filled[74].isDoubtful)
        XCTAssertFalse(filled[39].restartsLag)
    }

    func testLagRestartsAtItsStartingValue() {
        var steps = VO2Fixtures.climb(steps: 4, speed: 1.3, grade: 5)
        steps[2].restartsLag = true
        let lagged = VO2HeartRateModel.lagged([20, 20, 20, 20], steps: steps, timeConstant: 57, start: VO2Units.lagStart)
        let gain = 1 - exp(-VO2Units.stepSeconds / 57)
        XCTAssertEqual(lagged[0], VO2Units.lagStart + gain * (20 - VO2Units.lagStart), accuracy: 1e-12)
        XCTAssertEqual(lagged[2], lagged[0], accuracy: 1e-12)
    }

    // MARK: Linear algebra (sections 9.2 and 9.5)

    /// Prior mean 0, P = [[4, 1], [1, 2]], one observation of the first term
    /// of 2 with variance 1: S = 5, K = [0.8, 0.2].
    func testJosephUpdateMatchesAHandCalculation() {
        let belief = VO2Belief(mean: VO2Vector(values: [0, 0]), covariance: VO2Matrix(rows: 2, columns: 2, storage: [4, 1, 1, 2]))
        let first = VO2AnchorUpdate.josephUpdate(belief, row: [1, 0], value: 2, variance: 1)
        assertEqual(first.mean.values, [1.6, 0.4])
        assertEqual(first.covariance.storage, [0.8, 0.2, 0.2, 1.8])
        let sum = VO2AnchorUpdate.josephUpdate(belief, row: [1, 1], value: 3, variance: 1)
        assertEqual(sum.mean.values, [5.0 / 3, 1])
        assertEqual(sum.covariance.storage, [11.0 / 9, -6.0 / 9, -6.0 / 9, 1])
    }

    func testCholeskyInverseRoundTrip() throws {
        let size = VO2Param.persistentCount
        let factor = VO2Matrix(rows: size, columns: size, storage: (0 ..< size * size).map { sin(Double($0 + 1)) })
        let matrix = (factor.transposed * factor + VO2Matrix.identity(size).scaled(0.5)).symmetrized
        let inverse = try XCTUnwrap(VO2Linear.inverse(matrix))
        assertEqual((matrix * inverse).storage, VO2Matrix.identity(size).storage, accuracy: 1e-9)
        let solved = try XCTUnwrap(VO2Linear.solve(matrix, Array(repeating: 1, count: size)))
        assertEqual(matrix * solved, Array(repeating: 1, count: size), accuracy: 1e-9)
    }

    func testCholeskyRefusesAMatrixThatIsNotPositiveDefinite() {
        let matrix = VO2Matrix(rows: 2, columns: 2, storage: [1, 2, 2, 1])
        XCTAssertNil(VO2Linear.cholesky(matrix))
        XCTAssertNil(VO2Linear.inverse(matrix))
        XCTAssertFalse(VO2Linear.isPositiveDefinite(matrix))
    }

    func assertEqual(_ actual: [Double], _ expected: [Double], accuracy: Double = 1e-12, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (index, pair) in zip(actual, expected).enumerated() {
            XCTAssertEqual(pair.0, pair.1, accuracy: accuracy, "entry \(index)", file: file, line: line)
        }
    }
}
