import BureauCore

/// Permissions as the server's own commands name them: `read.todos` for everyone's.
func may(_ names: String...) -> Set<Permission> { Set(names.flatMap { Permission.named($0)! }) }
func may(_ names: String...) -> [Permission] { names.flatMap { Permission.named($0)! }.sorted { $0.rawValue < $1.rawValue } }
