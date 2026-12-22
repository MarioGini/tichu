import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Card;
import 'package:tichu/game/turn/tichu_data.dart';
import 'package:tichu/game/turn/wish_logic.dart';

/// Dialog for declaring a card-face wish when playing the Mah Jong.
class WishDialog extends StatefulWidget {
  const WishDialog({super.key, this.defaultWish});

  final CardFace? defaultWish;

  @override
  State<WishDialog> createState() => _WishDialogState();
}

class _WishDialogState extends State<WishDialog> {
  static final List<CardFace> _wishChoices = <CardFace>[
    CardFace.none,
    ...CardFace.values.where(isWishableFace),
  ];

  late CardFace _selected;

  @override
  void initState() {
    super.initState();
    final def = widget.defaultWish;
    _selected = (def != null && _wishChoices.contains(def))
        ? def
        : CardFace.none;
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter): _confirm,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): _confirm,
      // The arrows do not move the focus: Enter always confirms.
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () {},
      const SingleActivator(LogicalKeyboardKey.arrowRight): () {},
    },
    child: Focus(
      autofocus: true,
      child: AlertDialog(
        // Wider on landscape phones (fewer chip rows) and scrollable when short.
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        title: const Text('Declare a wish'),
        content: SizedBox(
          width:
              MediaQuery.sizeOf(context).width >
                  MediaQuery.sizeOf(context).height
              ? 560
              : 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Wish: ${_labelFor(_selected)}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _wishChoices
                    .map(
                      (face) => ChoiceChip(
                        label: Text(_labelFor(face)),
                        selected: face == _selected,
                        onSelected: (_) {
                          setState(() {
                            _selected = face;
                          });
                        },
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(onPressed: _confirm, child: const Text('Confirm')),
        ],
      ),
    ),
  );

  void _confirm() => Navigator.of(context).pop(_selected);

  static String _labelFor(CardFace face) =>
      face == CardFace.none ? 'No wish' : rankLabel(face);
}
