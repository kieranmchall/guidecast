import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, StatefulWidget, State, Widget, runApp;

void main() => runApp(const GcApp(home: Gallery()));

/// Synthetic controls only. No credentials are stored or sent.
class Gallery extends StatefulWidget {
  const Gallery({super.key});

  @override
  State<Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<Gallery> {
  bool selected = true;
  bool loading = false;

  @override
  Widget build(BuildContext context) => GcPage(
    title: 'Guidecast',
    description: 'Use Tab or the arrow keys to move. Press Enter to choose.',
    body: GcSections(
      primary: GcPanel(
        title: 'Provider details',
        child: GcForm(
          children: [
            GcTextField(
              label: 'Server address',
              autofocus: true,
              onChanged: (_) {},
            ),
            GcTextField(label: 'Username', onChanged: (_) {}),
            GcPasswordField(label: 'Password', onChanged: (_) {}),
            GcButton(
              label: loading ? 'Cancel' : 'Test connection',
              onPressed: () => setState(() => loading = !loading),
            ),
            if (loading)
              GcButton(
                label: 'Review connection',
                kind: GcButtonKind.secondary,
                onPressed: () => GcConfirmation.ask(
                  context,
                  title: 'Connect without encryption?',
                  message: 'Your login could be visible to other people on this network.',
                  cancel: 'Go back',
                  confirm: 'Continue',
                ),
              ),
            if (loading)
              const GcStatus(
                kind: GcStatusKind.loading,
                message: 'Checking connection…',
              )
            else
              const GcStatus(
                kind: GcStatusKind.error,
                message: 'Server unavailable. Check the address and try again.',
              ),
          ],
        ),
      ),
      secondary: GcPanel(
        title: 'Channel list',
        child: GcForm(
          children: [
            GcButton(
              label: 'Favourites only',
              selected: selected,
              kind: GcButtonKind.secondary,
              onPressed: () => setState(() => selected = !selected),
            ),
            const GcButton(label: 'Edit channels', onPressed: null),
            const GcStatus(
              kind: GcStatusKind.loading,
              message: 'Loading channels…',
            ),
          ],
        ),
      ),
    ),
  );
}
