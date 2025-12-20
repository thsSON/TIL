import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.util.Stack;

public class baekjoon_1874{
    public static void main(String args[]) throws NumberFormatException, IOException{
        BufferedReader br = new BufferedReader(new InputStreamReader(System.in));
        StringBuilder sb = new StringBuilder();

        int n = Integer.parseInt(br.readLine());
        int target, num = 1;
        Stack<Integer> stack = new Stack<>();

        for(int i = 0; i < n; i++){
            target = Integer.parseInt(br.readLine());

            while(num <= target){
                stack.push(num++);
                sb.append("+\n");
            }

            if (!stack.isEmpty() && stack.peek() == target) {
                stack.pop(); 
                sb.append("-\n");
            } else {
                System.out.println("NO");
                return;
            }
            
        }
        
        System.out.print(sb);
    }
}
