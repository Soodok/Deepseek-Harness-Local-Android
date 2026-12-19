import 'package:flutter/services.dart';

/// Haptic punctuation for the two moments this UI can actually prove: a
/// submission its own controller accepted, and the composer really moving into
/// editing one message.
///
/// Flutter's own Android mapping is used on purpose - a light impact reaches
/// `HapticFeedbackConstants.VIRTUAL_KEY` and a selection reaches `CLOCK_TICK` -
/// because it is the path the person's system touch feedback switch already
/// governs. Nothing here reads an in-app motion preference: reduced animation is
/// not a haptics switch. The platform answer never decides whether the business
/// action happened either: a device without a motor, a silenced system switch or
/// a channel error all end at [Future.ignore], which is why a haptic can not
/// turn a send or an edit into a failure.
class InteractionHaptics {
  const InteractionHaptics._();

  /// One light tick right after a send was accepted, a queued one included.
  /// Empty, unsendable, refused, failed, repeated and rebuilt submissions never
  /// reach here.
  static void sendAccepted() => HapticFeedback.lightImpact().ignore();

  /// One selection tick right after the composer really entered editing this
  /// message. A cancelled switch, a re-tap on the row already open, typing and a
  /// rebuild never reach here.
  static void editEntered() => HapticFeedback.selectionClick().ignore();

  /// One selection tick after a mode is selected or enabled in the welcome
  /// picker.
  static void modeSelected() => HapticFeedback.selectionClick().ignore();

  /// One selection tick when the reasoning effort lands on a different level,
  /// once per level crossed while dragging. Re-landing on the same level and
  /// rebuilds never reach here.
  static void effortStepped() => HapticFeedback.selectionClick().ignore();

  /// One selection tick for a choice that takes effect at once: picking a
  /// model, or flipping light and dark from the header card. Opening or
  /// closing a provider group is only browsing and stays silent.
  static void optionChosen() => HapticFeedback.selectionClick().ignore();

  /// One firmer tick when a long press on send really opened the choice
  /// between interjecting and queueing.
  static void deliveryChoiceOpened() => HapticFeedback.mediumImpact().ignore();

  /// One firmer tick when a long press folds the header cards into symbols
  /// or unfolds them back: the same weight as the system's long-press
  /// feedback, so the change of form is felt before it is seen.
  static void deckFolded() => HapticFeedback.mediumImpact().ignore();

  /// One selection tick each time another card comes to the front: a swipe
  /// on the stacked cards, or the symbol wheel turning past a notch while it
  /// is dragged (once per notch crossed, like a detent). A swipe too short to
  /// move a card and a wheel let go on the same notch stay silent.
  static void deckStepped() => HapticFeedback.selectionClick().ignore();

  /// One selection tick when a workspace really opens or closes: the
  /// workspace menu dropping open, or a workspace group in the conversation
  /// list folding or unfolding.
  static void workspaceToggled() => HapticFeedback.selectionClick().ignore();
}
