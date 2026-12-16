import Foundation

/// A small dense symmetric-friendly matrix for the VO2max solver: at most 16
/// by 16, so plain loops and a Cholesky factor are all it needs.
struct VO2Matrix: Codable, Equatable, Sendable {
    let rows: Int
    let columns: Int
    var storage: [Double]

    init(rows: Int, columns: Int, storage: [Double]) {
        self.rows = rows
        self.columns = columns
        self.storage = storage
    }

    init(rows: Int, columns: Int) {
        self.init(rows: rows, columns: columns, storage: Array(repeating: 0, count: rows * columns))
    }

    static func diagonal(_ values: [Double]) -> VO2Matrix {
        var matrix = VO2Matrix(rows: values.count, columns: values.count)
        for index in values.indices {
            matrix[index, index] = values[index]
        }
        return matrix
    }

    static func identity(_ size: Int) -> VO2Matrix {
        diagonal(Array(repeating: 1, count: size))
    }

    subscript(_ row: Int, _ column: Int) -> Double {
        get { storage[row * columns + column] }
        set { storage[row * columns + column] = newValue }
    }

    var isSquare: Bool { rows == columns }

    func row(_ index: Int) -> [Double] {
        Array(storage[(index * columns) ..< ((index + 1) * columns)])
    }

    func column(_ index: Int) -> [Double] {
        (0 ..< rows).map { self[$0, index] }
    }

    var transposed: VO2Matrix {
        var result = VO2Matrix(rows: columns, columns: rows)
        for row in 0 ..< rows {
            for column in 0 ..< columns {
                result[column, row] = self[row, column]
            }
        }
        return result
    }

    static func * (lhs: VO2Matrix, rhs: VO2Matrix) -> VO2Matrix {
        var result = VO2Matrix(rows: lhs.rows, columns: rhs.columns)
        let rightColumns = (0 ..< rhs.columns).map { rhs.column($0) }
        for row in 0 ..< lhs.rows {
            let left = lhs.row(row)
            for column in 0 ..< rhs.columns {
                result[row, column] = VO2Linear.dot(left, rightColumns[column])
            }
        }
        return result
    }

    static func * (lhs: VO2Matrix, rhs: [Double]) -> [Double] {
        (0 ..< lhs.rows).map { VO2Linear.dot(lhs.row($0), rhs) }
    }

    static func + (lhs: VO2Matrix, rhs: VO2Matrix) -> VO2Matrix {
        VO2Matrix(rows: lhs.rows, columns: lhs.columns, storage: zip(lhs.storage, rhs.storage).map(+))
    }

    static func - (lhs: VO2Matrix, rhs: VO2Matrix) -> VO2Matrix {
        VO2Matrix(rows: lhs.rows, columns: lhs.columns, storage: zip(lhs.storage, rhs.storage).map(-))
    }

    func scaled(_ factor: Double) -> VO2Matrix {
        VO2Matrix(rows: rows, columns: columns, storage: storage.map { $0 * factor })
    }

    /// (A + Aᵀ) / 2.
    var symmetrized: VO2Matrix {
        let transpose = transposed
        return VO2Matrix(rows: rows, columns: columns, storage: zip(storage, transpose.storage).map { ($0 + $1) / 2 })
    }

    var diagonalValues: [Double] {
        (0 ..< min(rows, columns)).map { self[$0, $0] }
    }

    /// The square block for the given indices, in their order.
    func submatrix(_ indices: [Int]) -> VO2Matrix {
        var result = VO2Matrix(rows: indices.count, columns: indices.count)
        for (newRow, oldRow) in indices.enumerated() {
            for (newColumn, oldColumn) in indices.enumerated() {
                result[newRow, newColumn] = self[oldRow, oldColumn]
            }
        }
        return result
    }

    /// The same matrix with the given square block written back in.
    func replacingSubmatrix(_ indices: [Int], with block: VO2Matrix) -> VO2Matrix {
        var result = self
        for (newRow, oldRow) in indices.enumerated() {
            for (newColumn, oldColumn) in indices.enumerated() {
                result[oldRow, oldColumn] = block[newRow, newColumn]
            }
        }
        return result
    }
}

/// Vector arithmetic and the Cholesky factorization used for every solve.
enum VO2Linear {
    static func dot(_ lhs: [Double], _ rhs: [Double]) -> Double {
        var sum = 0.0
        for index in lhs.indices {
            sum += lhs[index] * rhs[index]
        }
        return sum
    }

    static func add(_ lhs: [Double], _ rhs: [Double]) -> [Double] {
        zip(lhs, rhs).map(+)
    }

    static func subtract(_ lhs: [Double], _ rhs: [Double]) -> [Double] {
        zip(lhs, rhs).map(-)
    }

    /// Lower-triangular L with A = L·Lᵀ, or nil when A is not positive definite.
    static func cholesky(_ matrix: VO2Matrix) -> VO2Matrix? {
        guard matrix.isSquare else { return nil }
        var lower = VO2Matrix(rows: matrix.rows, columns: matrix.columns)
        for column in 0 ..< matrix.rows {
            guard let pivot = choleskyPivot(matrix, lower, column) else { return nil }
            lower[column, column] = pivot
            for row in (column + 1) ..< max(column + 1, matrix.rows) {
                lower[row, column] = (matrix[row, column] - partialDot(lower, row, column, column)) / pivot
            }
        }
        return lower
    }

    private static func choleskyPivot(_ matrix: VO2Matrix, _ lower: VO2Matrix, _ column: Int) -> Double? {
        let value = matrix[column, column] - partialDot(lower, column, column, column)
        guard value > 0, value.isFinite else { return nil }
        return value.squareRoot()
    }

    /// Σ_{k<limit} L[a,k]·L[b,k].
    private static func partialDot(_ lower: VO2Matrix, _ rowA: Int, _ rowB: Int, _ limit: Int) -> Double {
        var sum = 0.0
        for index in 0 ..< limit {
            sum += lower[rowA, index] * lower[rowB, index]
        }
        return sum
    }

    /// Solves A·x = b given A's Cholesky factor.
    static func solve(lower: VO2Matrix, _ rhs: [Double]) -> [Double] {
        let size = lower.rows
        var forward = Array(repeating: 0.0, count: size)
        for row in 0 ..< size {
            forward[row] = (rhs[row] - rowDot(lower, row, forward, upTo: row)) / lower[row, row]
        }
        var result = Array(repeating: 0.0, count: size)
        for row in stride(from: size - 1, through: 0, by: -1) {
            result[row] = (forward[row] - columnDot(lower, row, result, from: row + 1)) / lower[row, row]
        }
        return result
    }

    private static func rowDot(_ lower: VO2Matrix, _ row: Int, _ vector: [Double], upTo limit: Int) -> Double {
        var sum = 0.0
        for index in 0 ..< limit {
            sum += lower[row, index] * vector[index]
        }
        return sum
    }

    private static func columnDot(_ lower: VO2Matrix, _ column: Int, _ vector: [Double], from start: Int) -> Double {
        var sum = 0.0
        for index in start ..< max(start, lower.rows) {
            sum += lower[index, column] * vector[index]
        }
        return sum
    }

    /// A⁻¹ through its Cholesky factor, or nil when A is not positive definite.
    static func inverse(_ matrix: VO2Matrix) -> VO2Matrix? {
        guard let lower = cholesky(matrix) else { return nil }
        var result = VO2Matrix(rows: matrix.rows, columns: matrix.columns)
        for column in 0 ..< matrix.columns {
            var unit = Array(repeating: 0.0, count: matrix.rows)
            unit[column] = 1
            let solved = solve(lower: lower, unit)
            for row in 0 ..< matrix.rows {
                result[row, column] = solved[row]
            }
        }
        return result.symmetrized
    }

    /// Solves A·x = b, or nil when A is not positive definite.
    static func solve(_ matrix: VO2Matrix, _ rhs: [Double]) -> [Double]? {
        guard let lower = cholesky(matrix) else { return nil }
        return solve(lower: lower, rhs)
    }

    static func isPositiveDefinite(_ matrix: VO2Matrix) -> Bool {
        cholesky(matrix) != nil
    }
}
