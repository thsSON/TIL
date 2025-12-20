import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;

public class Main {
    public static void main(String[] args) throws IOException {
        BufferedReader br = new BufferedReader(new InputStreamReader(System.in));
        StringBuilder sb = new StringBuilder();
        
        int n = Integer.parseInt(br.readLine());
        int[] stack = new int[n];
        int top = -1;
        int nextNum = 1; // 스택에 넣을 다음 숫자 (1, 2, 3...)

        for (int i = 0; i < n; i++) {
            int target = Integer.parseInt(br.readLine()); // 만들어야 하는 숫자

            // 1. 타겟 숫자에 도달할 때까지 push
            while (nextNum <= target) {
                stack[++top] = nextNum++;
                sb.append("+\n");
            }

            // 2. 스택의 top이 타겟과 일치하면 pop
            if (top != -1 && stack[top] == target) {
                top--;
                sb.append("-\n");
            } else {
                // 3. 일치하지 않으면 이 수열은 만들 수 없음
                System.out.println("NO");
                return; // 즉시 종료
            }
        }

        System.out.print(sb);
    }
}