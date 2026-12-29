import Foundation

// calc: a calculator REPL, the program under test.
//
//   calc [--history <file>] [--eval <expression>]
//
// Interactive mode prints "> ", reads a line, and prints the result:
//   2 + 3          → 5            (+ - * / on integers, left to right)
//   let x = 4 * 5  → x = 20
//   x - 1          → 19
//   slow 500       → slept 500ms   (for timeout tests)
//   quit           → exits with status 0
// Errors go to standard error as "error: …", and the prompt comes back.
// With --history, every accepted line is appended to the file.
// With --eval, it prints one result and exits (status 1 on an error).

@main
struct Calc {

    static func main() {
        var arguments = CommandLine.arguments.dropFirst()
        var history: FileHandle?
        var evaluate: String?
        while let argument = arguments.popFirst() {
            switch argument {
            case "--history":
                let path = arguments.popFirst() ?? "history.txt"
                FileManager.default.createFile(atPath: path, contents: nil)
                history = FileHandle(forWritingAtPath: path)
            case "--eval":
                evaluate = arguments.popFirst()
            default:
                FileHandle.standardError.write(Data("error: unknown argument \(argument)\n".utf8))
                exit(2)
            }
        }
        var calculator = Calculator()
        if let evaluate {
            do {
                print(try calculator.run(evaluate))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("error: \(error)\n".utf8))
                exit(1)
            }
        }
        while true {
            print("> ", terminator: "")
            // The prompt doesn't end a line, so it isn't written on its own.
            // (nil: every stream. Swift 6 doesn't allow `stdout` on Linux.)
            fflush(nil)
            guard let line = readLine() else {
                exit(0)
            }
            let input = line.trimmingCharacters(in: .whitespaces)
            if input == "quit" {
                exit(0)
            }
            if input.isEmpty {
                continue
            }
            do {
                print(try calculator.run(input))
                history?.write(Data((input + "\n").utf8))
            } catch {
                FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            }
        }
    }
}

struct Calculator {

    struct Failure: Error, CustomStringConvertible {

        var description: String
    }

    var variables: [String: Int] = [:]

    mutating func run(_ input: String) throws -> String {
        let words = input.split(separator: " ").map(String.init)
        if words.first == "slow", words.count == 2, let milliseconds = Int(words[1]) {
            Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            return "slept \(milliseconds)ms"
        }
        if words.first == "let", words.count >= 4, words[2] == "=" {
            let name = words[1]
            guard name.allSatisfy(\.isLetter) else {
                throw Failure(description: "\"\(name)\" isn't a name")
            }
            let value = try evaluate(Array(words.dropFirst(3)))
            variables[name] = value
            return "\(name) = \(value)"
        }
        return String(try evaluate(words))
    }

    func evaluate(_ words: [String]) throws -> Int {
        guard let first = words.first else {
            throw Failure(description: "nothing to evaluate")
        }
        var result = try value(first)
        var index = 1
        while index < words.count {
            guard index + 1 < words.count else {
                throw Failure(description: "\(words[index]) needs a right-hand side")
            }
            let right = try value(words[index + 1])
            switch words[index] {
            case "+": result += right
            case "-": result -= right
            case "*": result *= right
            case "/":
                guard right != 0 else { throw Failure(description: "division by zero") }
                result /= right
            default: throw Failure(description: "unknown operator \(words[index])")
            }
            index += 2
        }
        return result
    }

    func value(_ word: String) throws -> Int {
        if let number = Int(word) {
            return number
        }
        guard let value = variables[word] else {
            throw Failure(description: "unknown name \(word)")
        }
        return value
    }
}
