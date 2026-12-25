/// The skills themselves. The first is what every agent needs; the others are things to ask for.
public extension AgentSkill {
    static let all = [
        AgentSkill(id: "bureau", title: "Bureau", summary: "When to look things up, how to do a to-do you give it, and when to stay quiet.", text: """
            ---
            name: bureau
            description: The owner's to-dos and notes. Use it to see what they have on, to do a to-do they gave you, and to add to-dos, projects or notes for them.
            ---

            Start with catch_up.

            """),
        AgentSkill(id: "bureau-plan-day", title: "Plan my day", summary: "Goes through Today with you and sets a realistic day.", text: """
            ---
            name: bureau-plan-day
            description: Plan the owner's day in Bureau.
            ---

            Start with catch_up.

            """),
    ]
}
