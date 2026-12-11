import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// An AppBar title with the installed release version when available.
class AppBarVersionTitle extends StatefulWidget {
  const AppBarVersionTitle({
    super.key,
    required this.title,
    this.loadPackageInfo = PackageInfo.fromPlatform,
  });

  final String title;
  final Future<PackageInfo> Function() loadPackageInfo;

  @override
  State<AppBarVersionTitle> createState() => _AppBarVersionTitleState();
}

class _AppBarVersionTitleState extends State<AppBarVersionTitle> {
  late final Future<String> _version = Future.sync(
    widget.loadPackageInfo,
  ).then((info) => info.version.trim());

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _version,
      builder: (context, snapshot) {
        final title = Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
        final version = snapshot.data;
        if (version == null || version.isEmpty) {
          return title;
        }

        final versionStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
              color: DefaultTextStyle.of(context).style.color,
            );
        return Semantics(
          label: '${widget.title}, version $version',
          excludeSemantics: true,
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(child: title),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth / 2,
                    ),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 6),
                      child: Text(
                        'v$version',
                        style: versionStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
