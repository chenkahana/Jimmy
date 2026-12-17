import Foundation
import SwiftUI

/// Centralized task cancellation manager
/// Implements Phase 6 requirement: "Remove blocking calls; cancel Tasks on disappear"
@MainActor
final class TaskCancellationManager: ObservableObject {
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var taskGroups: [String: Set<String>] = [:]
    
    /// Register a task with automatic cancellation management
    /// - Parameters:
    ///   - task: The task to manage
    ///   - id: Unique identifier for the task
    ///   - group: Optional group name for batch operations
    func registerTask(_ task: Task<Void, Never>, id: String, group: String? = nil) {
        // Cancel existing task with same ID
        if let existingTask = activeTasks[id] {
            existingTask.cancel()
        }
        
        activeTasks[id] = task
        
        // Add to group if specified
        if let group = group {
            taskGroups[group, default: Set()].insert(id)
        }
        // Auto-cleanup when task completes
        Task {
            await task.value
            self.unregisterTask(id: id)
        }
    }
    
    /// Cancel all active tasks
    func cancelAllTasks() {
        let taskCount = activeTasks.count
        
        for (_, task) in activeTasks {
            task.cancel()
        }
        
        activeTasks.removeAll()
        taskGroups.removeAll()
        
    }
    
    /// Get active task count
    var activeTaskCount: Int {
        activeTasks.count
    }
    
    /// Get active task IDs
    var activeTaskIds: [String] {
        Array(activeTasks.keys)
    }
    
    private func unregisterTask(id: String) {
        activeTasks.removeValue(forKey: id)
        
        // Remove from all groups
        for (groupName, taskIds) in taskGroups {
            if taskIds.contains(id) {
                taskGroups[groupName]?.remove(id)
                if taskGroups[groupName]?.isEmpty == true {
                    taskGroups.removeValue(forKey: groupName)
                }
            }
        }
        
    }
    
    deinit {
        Task { [weak self] in
            await self?.cancelAllTasks()
        }
    }
}

// MARK: - Task Extensions

extension Task where Success == Void, Failure == Never {
    /// Create a managed task that automatically registers with TaskCancellationManager
    /// - Parameters:
    ///   - id: Unique identifier
    ///   - group: Optional group name
    ///   - manager: Task cancellation manager
    ///   - operation: The async operation to perform
    /// - Returns: The created task
    @MainActor
    static func managed(
        id: String,
        group: String? = nil,
        manager: TaskCancellationManager,
        operation: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        let task = Task {
            await operation()
        }
        
        manager.registerTask(task, id: id, group: group)
        return task
    }
}
