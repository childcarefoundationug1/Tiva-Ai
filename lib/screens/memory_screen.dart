import 'package:flutter/material.dart';

import '../services/local_store.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

class MemoryScreen extends StatefulWidget {
  const MemoryScreen({super.key});
  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  final store = LocalStore();
  final input = TextEditingController();
  List<String> memories = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final result = await store.loadMemories();
    if (!mounted) return;
    setState(() {
      memories = result;
      loading = false;
    });
  }

  Future<void> add() async {
    final value = input.text.trim();
    if (value.isEmpty) return;
    await store.addMemory(value);
    input.clear();
    await load();
  }

  Future<void> remove(String value) async {
    await store.deleteMemory(value);
    await load();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Your personal notes',
          style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 7),
        const Text(
          'Add details you want TIVA to keep on this device. You can review or delete them anytime.',
          style: TextStyle(color: TivaColors.muted, height: 1.45),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: input,
                decoration: const InputDecoration(
                  hintText: 'e.g. I prefer short explanations',
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: add,
              icon: const Icon(Icons.add),
              style: IconButton.styleFrom(backgroundColor: TivaColors.purple),
            ),
          ],
        ),
        const SizedBox(height: 18),
        const Text(
          'SAVED ON THIS DEVICE',
          style: TextStyle(
            color: TivaColors.muted,
            letterSpacing: 1.3,
            fontSize: 10,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : memories.isEmpty
              ? const Center(
                  child: Text(
                    'No saved notes yet.',
                    style: TextStyle(color: TivaColors.muted),
                  ),
                )
              : ListView.builder(
                  itemCount: memories.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: GlassPanel(
                      padding: EdgeInsets.zero,
                      radius: BorderRadius.circular(18),
                      child: ListTile(
                        leading: const Icon(
                          Icons.bookmark_outline,
                          color: TivaColors.cyan,
                        ),
                        title: Text(
                          memories[index],
                          style: const TextStyle(fontSize: 13),
                        ),
                        trailing: IconButton(
                          icon: const Icon(
                            Icons.delete_outline,
                            color: TivaColors.muted,
                          ),
                          onPressed: () => remove(memories[index]),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    ),
  );
}
