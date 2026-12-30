import SwiftUI

/// Menu entries for every project, with a submenu where there is a choice of groups.
struct ProjectChoices: View {
  let projects: [Project]
  let pick: (UUID, UUID?) -> Void
  var body: some View {
    ForEach(projects) { project in
      if project.groups.count > 1 {
        Menu(project.name) {
          ForEach(project.groups) { group in Button(group.name) { pick(project.id, group.id) } }
        }
      } else {
        Button(project.name) { pick(project.id, project.groups.first?.id) }
      }
    }
  }
}
