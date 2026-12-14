import 'package:material_ui/material_ui.dart';

import '../model/chat_model.dart';
import '../bridge/host_bridge.dart';
import 'tool_content_view.dart';
import 'tool_process_card.dart';

/// One tool step in the transcript.
///
/// Every step renders through [ToolProcessCard], so a long run of tool calls
/// shares one row style and one fold/unfold behaviour. Steps the card shows as
/// structured sections (command, edits, reasoning) keep their plan and
/// resources below the card; any other step folds them into its single output
/// section.
class ToolRunCard extends StatelessWidget {
  const ToolRunCard({
    super.key,
    required this.tool,
    this.showDivider = false,
    this.showPlan = true,
    this.compact = false,
    this.executionReasoning,
  });
  final ToolRun tool;
  final bool showDivider;
  final bool showPlan;
  final bool compact;
  final String? executionReasoning;

  @override
  Widget build(BuildContext context) {
    final content = tool.content;
    final structured =
        content != null &&
        (content.reasoning.isNotEmpty ||
            content.command != null ||
            content.edits.isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ToolProcessCard(
          tool: tool,
          compact: compact,
          showPlan: showPlan,
          executionReasoning: executionReasoning,
        ),
        if (structured &&
            (content.resources.isNotEmpty ||
                (showPlan && content.steps.isNotEmpty)))
          ToolContentView(
            content: content,
            showPlan: showPlan,
            showAgents: false,
            onOpenResource: HostBridge.openResource,
          ),
      ],
    );
  }
}
