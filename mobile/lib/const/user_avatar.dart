import 'package:app/repo/auth_repo.dart';
import 'package:flutter/material.dart';

class UserAvatar extends StatelessWidget {
  final String? avatarUrl;
  final double radius;
  final bool isOnline;
  final bool showOnlineBadge;

  const UserAvatar({
    super.key,
    this.avatarUrl,
    this.radius = 20,
    this.isOnline = false,
    this.showOnlineBadge = true,
  });

  @override
  Widget build(BuildContext context) {
    final resolved = AuthRepo().resolveMediaUrl(avatarUrl);
    final hasImage = resolved != null && resolved.isNotEmpty;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cachePx = (radius * 2 * dpr).round().clamp(32, 512);
    final ImageProvider? imageProvider = hasImage
        ? ResizeImage.resizeIfNeeded(
            cachePx,
            cachePx,
            NetworkImage(resolved),
          )
        : null;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        CircleAvatar(
          radius: radius,
          backgroundImage: imageProvider,
          onBackgroundImageError: hasImage ? (_, _) {} : null,
          child: hasImage ? null : Icon(Icons.person, size: radius),
        ),
        if (showOnlineBadge && isOnline)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: radius * 0.55,
              height: radius * 0.55,
              decoration: BoxDecoration(
                color: const Color(0xFF22C55E),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 1.5),
              ),
            ),
          ),
      ],
    );
  }
}

String formatTimeOnly(DateTime? dt) {
  if (dt == null) return '';
  final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final minute = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '$hour12:$minute $period';
}

String formatChatListTime(DateTime? dt) {
  if (dt == null) return '';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(dt.year, dt.month, dt.day);
  final diffDays = today.difference(target).inDays;

  if (diffDays == 0) {
    return formatTimeOnly(dt);
  }
  if (diffDays == 1) {
    return 'Yesterday';
  }
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${dt.day} ${months[dt.month - 1]}';
}

String formatPresenceText(bool isOnline, DateTime? lastSeen) {
  if (isOnline) return 'Online';
  if (lastSeen == null) return 'Offline';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(lastSeen.year, lastSeen.month, lastSeen.day);
  final diffDays = today.difference(target).inDays;

  if (diffDays == 0) {
    return 'Last seen today at ${formatTimeOnly(lastSeen)}';
  }
  if (diffDays == 1) {
    return 'Last seen yesterday at ${formatTimeOnly(lastSeen)}';
  }
  return 'Last seen ${formatChatListTime(lastSeen)}';
}
