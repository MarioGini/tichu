/// How the app's bots pass at the schupf: the player's choice in the
/// game's options (`GameOptions.botSchupf`, `BotConfig.withSchupf`).
enum BotSchupf {
  /// The schupf net (`SchupfNet`): any card to anyone, by what the hand
  /// needs; no rule the partner could read.
  learned(
    'Schupf net',
    'The strongest: a net picks any card for anyone, by what suits the '
        'hand, not by a rule.',
  ),

  /// The strongest card to the partner, the two lowest to the opponents:
  /// an even one to the right, an odd one to the left. With both partners
  /// passing this way, an opponent never gets a pair from the team.
  bestToPartner(
    'Best card',
    'Strongest card to the partner, two low cards to the opponents '
        '(the even one to the right).',
  ),

  /// tichuengine.com's 2+HC Odd: the partner card tells how many high
  /// cards the hand holds; a partner bot's search reads it.
  twoHighCardsOdd(
    '2+HC Odd',
    'The partner card tells how many high cards (Aces, Phoenix, Dragon) '
        'the hand holds: one: that card; none: an even card; more: an odd '
        'card.',
  );

  const BotSchupf(this.label, this.description);

  final String label;
  final String description;
}
